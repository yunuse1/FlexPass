import { supabase } from '../supabase.js';
import { guardPage, PAGES } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, showPageNotice, renderTopMenu } from '../ui.js';
import { today, addDays, rpc, formatDateLong } from '../class-helpers.js';
import { avatarHtml } from '../avatar.js';
import { getActiveMembers, memberPicker } from '../member-picker.js';
import { onLiveRefresh } from '../notifications.js';

const me = await guardPage({ roles: ['instructor', 'admin'] });
const $ = (id) => document.getElementById(id);

let summary = [];
let types = [];
let picker = null;
const expanded = new Set();
const details = new Map();

if (me) init();

async function init() {
  renderTopMenu(me);
  $('refresh').addEventListener('click', () => { hideMessage($('page-message')); load(); });
  $('search-input').addEventListener('input', render);
  $('only-penalized').addEventListener('change', render);
  $('member-list').addEventListener('click', click);
  $('tab-summary').addEventListener('click', () => openTab('summary'));
  $('tab-add').addEventListener('click', () => openTab('add'));
  $('add-type').addEventListener('change', showTypeInfo);
  $('add-form').addEventListener('submit', addPenalty);
  $('rule-summary').innerHTML =
    `Class penalties are recorded automatically. Edit points and consequences under <a href="${PAGES.settings}#penalty">Settings → Penalty types</a> . ` +
    'Accepted excuses remove penalties. Member appeals are on the <a href="/management/approvals.html">Approvals</a> page.';

  $('add-date').value = today();
  $('add-date').max = today();
  $('add-date').min = addDays(today(), -90);

  const [members] = await Promise.all([getActiveMembers(), loadTypes()]);
  picker = memberPicker($('add-members'), members);

  await load();
  onLiveRefresh(load);
  $('loading').hidden = true;
  $('content').hidden = false;
}

function openTab(name) {
  const isSummary = name === 'summary';
  $('summary-tab').hidden = !isSummary;
  $('add-tab').hidden = isSummary;
  $('tab-summary').setAttribute('aria-selected', String(isSummary));
  $('tab-add').setAttribute('aria-selected', String(!isSummary));
}

async function load() {
  const { data, error } = await rpc('penalty_summary');
  if (error) return showPageNotice(error, 'error');
  summary = data;
  details.clear();
  render();
  await Promise.all([...expanded].map(loadDetails));
  render();
}

async function loadDetails(memberId) {
  const { data } = await supabase
    .from('penalties')
    .select(`id, session_date, points, status, excuse_note, sanction, note_text,
      class_info:classes (name, start_time), type_info:penalty_types (name),
      added_by_person:profiles!penalties_added_by_fkey (full_name),
      appeals:penalty_appeals (status)`)
    .eq('member_id', memberId)
    .order('session_date', { ascending: false })
    .order('created_at', { ascending: false })
    .limit(60);
  details.set(memberId, data ?? []);
}

function render() {
  const searched = $('search-input').value.trim().toLocaleLowerCase('en-GB');
  const only = $('only-penalized').checked;
  const visible = summary.filter((u) =>
    (!only || u.total > 0 || u.excused_count > 0 || u.appeal_count > 0) &&
    (!searched || u.full_name.toLocaleLowerCase('en-GB').includes(searched)));

  const penalized = summary.filter((u) => u.total > 0).length;
  $('counter').textContent = `${summary.length} members · ${penalized} members have active penalty points`;

  if (visible.length === 0) {
    $('member-list').innerHTML = `<li class="empty-list">${only ? 'No members have penalties 🎉' : 'No matching members.'}</li>`;
    return;
  }
  $('member-list').innerHTML = visible.map((u) => {
    const isExpanded = expanded.has(u.member_id);
    return `
      <li class="list-item">
        <div class="list-item__top">
          <div class="person">${avatarHtml(u.member_id, u.full_name, 40)}
            <div>
              <div class="list-item__name">${escapeHtml(u.full_name)}</div>
              <div class="list-item__sub">
                🟥 ${u.penalty_count} penalties${u.excused_count ? ` · 🟢 ${u.excused_count} removed` : ''}${u.appeal_count ? ` · ⚖️ ${u.appeal_count} appeal pending` : ''}
              </div>
            </div>
          </div>
          <div class="labels"><span class="label ${u.total > 0 ? 'label--penalty' : 'label--success'}" style="font-size:1rem">${u.total} points</span></div>
        </div>
        <div class="button-group">
          <button type="button" class="button button--secondary button--small" data-action="detail" data-member="${u.member_id}" aria-expanded="${isExpanded}">
            ${isExpanded ? 'Hide details' : 'Details'}</button>
        </div>
        ${isExpanded ? detailsHtml(u.member_id) : ''}
      </li>`;
  }).join('');
}

function detailsHtml(memberId) {
  const list = details.get(memberId);
  if (!list) return '<div class="note-row">Loading…</div>';
  if (list.length === 0) return '<div class="note-row">No penalty records.</div>';
  return `<ul class="participant-list">${list.map((c) => {
    const pendingAppeal = c.appeals.some((i) => i.status === 'pending');
    return `
    <li>
      <span>
        <b>${escapeHtml(c.type_info?.name ?? '')}</b> · ${c.class_info ? `${escapeHtml(c.class_info.name)} · ` : ''}${escapeHtml(formatDateLong(c.session_date))}
        <br>
        ${c.status === 'excused'
          ? `<span class="label label--success">Removed · ${c.points} points</span>${c.excuse_note ? ` <span class="muted">${escapeHtml(c.excuse_note)}</span>` : ''}`
          : `<span class="label label--penalty">+${c.points} points</span>`}
        ${pendingAppeal ? ' <span class="label label--warning">⚖️ Appeal pending</span>' : ''}
        ${c.sanction ? `<br><span class="muted">Consequence: ${escapeHtml(c.sanction)}</span>` : ''}
        ${c.note_text ? `<br><span class="muted">Note: ${escapeHtml(c.note_text)}</span>` : ''}
        ${c.added_by_person ? `<br><span class="muted">Added by: ${escapeHtml(c.added_by_person.full_name)}</span>` : ''}
      </span>
      ${c.status === 'excused'
        ? `<button type="button" class="button button--secondary button--small" data-action="restore" data-penalty="${c.id}" data-member="${memberId}">Restore penalty</button>`
        : `<button type="button" class="button button--secondary button--small" data-action="excused" data-penalty="${c.id}" data-member="${memberId}">Accept excuse</button>`}
    </li>`;
  }).join('')}</ul>`;
}

async function click(event) {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const memberId = button.dataset.member;
  hideMessage($('page-message'));

  if (button.dataset.action === 'detail') {
    if (expanded.has(memberId)) {
      expanded.delete(memberId);
    } else {
      expanded.add(memberId);
      await loadDetails(memberId);
    }
    return render();
  }

  const excuse = button.dataset.action === 'excused';
  let noteText = null;
  if (excuse) {
    noteText = window.prompt('Why remove it? (optional)');
    if (noteText === null) return;
  } else if (!confirm('Restore this penalty?')) {
    return;
  }
  const undo = setButtonBusy(button, '…');
  const { error } = await rpc('set_penalty_status', { p_penalty_id: button.dataset.penalty, p_active: !excuse, p_note: noteText });
  undo();
  if (error) return showPageNotice(error, 'error');
  showPageNotice(excuse ? '🟢 Penalty removed.' : 'Penalty restored.');
  await load();
}

// ---------- Add points ----------
async function loadTypes() {
  const { data } = await supabase
    .from('penalty_types')
    .select('code, name, points, sanction')
    .eq('automatic', false)
    .eq('active', true)
    .order('sort');
  types = (data ?? []).filter((term) => term.points > 0);
  $('add-type').innerHTML = types.length
    ? types.map((term) => `<option value="${escapeHtml(term.code)}">${escapeHtml(term.name)} · ${term.points} points</option>`).join('')
    : '<option value="">No penalty types defined (add one in Settings)</option>';
  showTypeInfo();
}

function showTypeInfo() {
  const term = types.find((x) => x.code === $('add-type').value);
  $('add-type-info').textContent = term
    ? `${term.points} penalty points${term.sanction ? ` · Consequence: ${term.sanction}` : ''}`
    : '';
}

async function addPenalty(event) {
  event.preventDefault();
  const message = $('add-message');
  hideMessage(message);
  const selected = picker.selectedItems();
  if (!$('add-type').value) return showMessage(message, 'Select a penalty type first.');
  if (selected.length === 0) return showMessage(message, 'Select at least one member.');
  if (!$('add-date').value) return showMessage(message, 'Choose the event date.');

  const term = types.find((x) => x.code === $('add-type').value);
  const names = selected.map((u) => u.full_name).join(', ');
  if (!confirm(`${names} — add “${term?.name}” (${term?.points} points) as a penalty? Members will be notified.`)) return;

  const undo = setButtonBusy($('add-submit'), 'Adding…');
  const { data, error } = await rpc('add_penalties', {
    p_member_ids: selected.map((u) => u.id),
    p_penalty_type: $('add-type').value,
    p_session_date: $('add-date').value,
    p_note: $('add-note').value.trim() || null,
  });
  undo();
  if (error) return showMessage(message, error);

  picker.clear();
  $('add-note').value = '';
  showMessage(message, `✓ ${data} members received a penalty: ${term?.name} (${term?.points} points).`, 'success');
  await load();
}
