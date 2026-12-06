import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { escapeHtml, showPageNotice, renderTopMenu } from '../ui.js';
import { classEmoji, rpc, formatTime, formatDateLong } from '../class-helpers.js';

const me = await guardPage({ roles: ['member'] });
const $ = (id) => document.getElementById(id);

const STATUS_LABELS = {
  on_time: { emoji: '✅', name: 'On time' },
  last_minute: { emoji: '⏱️', name: 'Last-minute arrival' },
  late: { emoji: '⏱️', name: 'Arrived late' },
  no_show: { emoji: '❌', name: 'No-show' },
  walk_in: { emoji: '🆓', name: 'Attended without booking' },
};

const timeFormat = new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Istanbul', hour: '2-digit', minute: '2-digit' });

if (me) init();

async function init() {
  renderTopMenu(me);

  const [list, total, rules, typeList] = await Promise.all([
    rpc('my_attendance'),
    rpc('my_penalty_total'),
    supabase.from('settings')
      .select('checkin_opens_min_before, on_time_min_before, checkin_closes_min_after')
      .maybeSingle(),
    supabase.from('penalty_types').select('code, points, sanction').eq('automatic', true),
  ]);

  if (list.error || total.error) {
    showPageNotice(list.error ?? total.error, 'error');
  } else {
    renderSummary(list.data, total.data);
    renderList(list.data);
  }
  if (rules.data) renderRules(rules.data, typeList.data ?? []);

  $('loading').hidden = true;
  $('content').hidden = false;
}

function renderSummary(rows, total) {
  $('penalty-total').textContent = String(total);
  const card = $('penalty-card');
  card.classList.toggle('penalty-large--clean', total === 0);
  $('penalty-description').textContent = total === 0 ? 'You have no penalty points 🎉' : 'Arrive on time to avoid penalty points 💪';

  const count = (d) => rows.filter((s) => s.status === d && s.penalty_status !== 'excused').length;
  $('n-on-time').textContent = String(rows.filter((s) => s.status === 'on_time').length);
  $('n-late').textContent = String(count('late') + count('last_minute'));
  $('n-no-show').textContent = String(count('no_show'));
}

function renderRules(k, types) {
  const term = Object.fromEntries(types.map((x) => [x.code, x]));
  const points = (code) => `<b>${term[code]?.points ?? 0} penalty points</b>${term[code]?.sanction ? ` (consequence: ${escapeHtml(term[code].sanction)})` : ''}`;
  $('rules').innerHTML = `
    <ul style="margin:0;padding-left:20px;line-height:1.7">
      <li>Check-in opens <b>${k.checkin_opens_min_before} minutes</b> before class starts.</li>
      <li>Check in <b>at least ${k.on_time_min_before} minutes early</b> to be on time (no points).</li>
      <li>Check in within the last <b>${k.on_time_min_before} minutes before class</b> for a last-minute arrival: ${points('last_minute')}.</li>
      <li>Check in within <b>${k.checkin_closes_min_after} minutes after class starts</b> to be late: ${points('late')}.</li>
      <li>${k.checkin_closes_min_after} minutes after class starts, check-in closes. If booked and absent, it is a <b>no-show</b>: ${points('no_show')}.</li>
      <li>If you cannot attend, send a cancellation note. If approved with a penalty: ${points('cancellation')}; after the deadline: ${points('late_cancellation')}. Your instructor may approve without a penalty.</li>
      <li>If a penalty seems wrong, you can appeal on <a href="/my-penalty-points.html">My penalty points</a>.</li>
    </ul>`;
}

function renderList(rows) {
  if (rows.length === 0) {
    $('attendance-list').innerHTML = '<p class="muted">No check-ins yet. Scan the QR code at your first class.</p>';
    return;
  }
  $('attendance-list').innerHTML = rows.map((s) => {
    const d = STATUS_LABELS[s.status] ?? { emoji: '•', name: s.status };
    let points = '';
    if (s.penalty_status === 'excused') {
      points = `<span class="label label--success">Excuse accepted · points removed</span>`;
    } else if (s.points > 0) {
      points = `<span class="label label--penalty">+${s.points} points</span>`;
    }
    const request = s.penalty_status === 'active'
      ? '<div><a class="button button--secondary button--small" style="margin-top:6px" href="/my-penalty-points.html">⚖️ Appeal on My penalty points</a></div>'
      : '';
    const alt = [
      `${formatTime(s.start_time)}`,
      s.scanned_at ? `scan ${timeFormat.format(new Date(s.scanned_at))}` : '',
      s.penalty_status === 'excused' && s.excuse_note ? escapeHtml(s.excuse_note) : '',
    ].filter(Boolean).join(' · ');
    return `
      <div class="attendance-row">
        <div class="attendance-row__emoji" aria-hidden="true">${d.emoji}</div>
        <div class="attendance-row__info">
          <div class="attendance-row__name">${classEmoji(s.class_name)} ${escapeHtml(s.class_name)} · ${escapeHtml(formatDateLong(s.session_date))}</div>
          <div class="attendance-row__sub">${escapeHtml(d.name)}${alt ? ` · ${alt}` : ''}</div>
          ${request}
        </div>
        ${points}
      </div>`;
  }).join('');
}

