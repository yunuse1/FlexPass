import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { escapeHtml, showPageNotice, renderTopMenu } from '../ui.js';
import { rpc, formatDateLong } from '../class-helpers.js';
import { requestNote } from '../note-dialog.js';
import { onLiveRefresh } from '../notifications.js';

const me = await guardPage({ roles: ['member'] });
const $ = (id) => document.getElementById(id);

const APPEAL_DAYS = 14;
const EMOJI = { no_show: '❌', late: '⏱️', last_minute: '⏱️', cancellation: '🙅', late_cancellation: '🙅' };

let penalties = [];

if (me) init();

async function init() {
  renderTopMenu(me);
  $('penalty-list').addEventListener('click', click);
  await Promise.all([load(), loadRules()]);
  onLiveRefresh(load);
  $('loading').hidden = true;
  $('content').hidden = false;
}

async function load() {
  const total = await rpc('my_penalty_total');
  if (total.error) return showPageNotice(total.error, 'error');
  const { data, error } = await supabase
    .from('penalties')
    .select(`id, session_date, penalty_type, points, status, excuse_note, sanction, note_text, created_at,
      class_info:classes (name), type_info:penalty_types (name),
      appeals:penalty_appeals (id, status, decision_note)`)
    .order('session_date', { ascending: false })
    .order('created_at', { ascending: false })
    .limit(100);
  if (error) return showPageNotice('Penalties could not be loaded. Refresh and try again.', 'error');
  penalties = data;
  renderSummary(total.data);
  renderList();
}

function renderSummary(total) {
  $('penalty-total').textContent = String(total);
  $('penalty-card').classList.toggle('penalty-large--clean', total === 0);
  $('penalty-description').textContent = total === 0
    ? 'You have no penalty points 🎉'
    : 'Arrive on time and follow the rules to avoid penalty points 💪';
}

async function loadRules() {
  const { data } = await supabase.from('penalty_types').select('name, points, sanction, automatic, active').order('sort');
  if (!data) return;
  const visible = data.filter((term) => term.points > 0 && (term.automatic || term.active));
  $('rules').innerHTML = `<ul style="margin:0;padding-left:20px;line-height:1.7">${visible.map((term) => `
    <li><b>${escapeHtml(term.name)}</b>: ${term.points} points${term.sanction ? ` · consequence: ${escapeHtml(term.sanction)}` : ''}</li>`).join('')}</ul>`;
}

const appeal = (c) => c.appeals.find((i) => i.status !== 'withdrawn');
const deadlinePassed = (c) => Date.now() - new Date(c.created_at).getTime() > APPEAL_DAYS * 864e5;

function renderList() {
  if (penalties.length === 0) {
    $('penalty-list').innerHTML = '<p class="muted">No penalties yet. Keep it up!</p>';
    return;
  }
  $('penalty-list').innerHTML = penalties.map((c) => {
    const it = appeal(c);
    const active = c.status === 'active';
    const subtitle = [c.class_info?.name, formatDateLong(c.session_date)].filter(Boolean).join(' · ');
    let points;
    if (active) points = `<span class="label label--penalty">+${c.points} points</span>`;
    else points = '<span class="label label--success">Removed</span>';

    let appealArea = '';
    if (it?.status === 'pending') {
      appealArea = `<div><span class="label label--warning">⏳ Appeal under review</span></div>
        <button type="button" class="button button--secondary button--small" style="margin-top:6px" data-action="withdraw" data-appeal="${it.id}">Withdraw appeal</button>`;
    } else if (it?.status === 'rejected') {
      appealArea = `<div><span class="label label--error">Your appeal was rejected</span>${it.decision_note ? ` <span class="muted">${escapeHtml(it.decision_note)}</span>` : ''}</div>`;
    } else if (it?.status === 'approved') {
      appealArea = '<div><span class="label label--success">Your appeal was accepted</span></div>';
    } else if (active && !deadlinePassed(c)) {
      appealArea = `<button type="button" class="button button--secondary button--small" style="margin-top:6px" data-action="appeal" data-penalty="${c.id}">⚖️ Appeal</button>`;
    } else if (active) {
      appealArea = `<div class="muted">Appeal period ended (${APPEAL_DAYS} days).</div>`;
    }

    return `
      <div class="attendance-row">
        <div class="attendance-row__emoji" aria-hidden="true">${EMOJI[c.penalty_type] ?? '🟥'}</div>
        <div class="attendance-row__info">
          <div class="attendance-row__name">${escapeHtml(c.type_info?.name ?? c.penalty_type)}</div>
          <div class="attendance-row__sub">${escapeHtml(subtitle)}</div>
          ${c.sanction && active ? `<div class="attendance-row__sub">Consequence: ${escapeHtml(c.sanction)}</div>` : ''}
          ${c.note_text ? `<div class="attendance-row__sub">Note: ${escapeHtml(c.note_text)}</div>` : ''}
          ${!active && c.excuse_note ? `<div class="attendance-row__sub">${escapeHtml(c.excuse_note)}</div>` : ''}
          ${appealArea}
        </div>
        ${points}
      </div>`;
  }).join('');
}

async function click(event) {
  const button = event.target.closest('button[data-action]');
  if (!button) return;

  if (button.dataset.action === 'withdraw') {
    if (!confirm('Withdraw your appeal?')) return;
    const s = await rpc('withdraw_penalty_appeal', { p_appeal_id: button.dataset.appeal });
    if (s.error) return showPageNotice(s.error, 'error');
    showPageNotice('Your appeal was withdrawn.');
    return load();
  }

  const c = penalties.find((x) => x.id === button.dataset.penalty);
  if (!c) return;
  const note = await requestNote({
    title: '⚖️ Appeal',
    description: `${c.type_info?.name ?? 'Penalty'} · ${formatDateLong(c.session_date)} · ${c.points} points. Your instructor or an administrator will read your note and decide.`,
    hint: 'Briefly explain why you disagree. At least three characters.',
    button: 'Send appeal',
  });
  if (note === null) return;
  const s = await rpc('submit_penalty_appeal', { p_penalty_id: c.id, p_note: note });
  if (s.error) return showPageNotice(s.error, 'error');
  showPageNotice('📨 Your appeal was sent for review. You will be notified of the decision.');
  await load();
}
