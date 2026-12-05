import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, updateApprovalBadge, showPageNotice, renderTopMenu } from '../ui.js';
import { formatDateTime, WEEKDAYS, rpc, formatTime, formatDateLong } from '../class-helpers.js';
import { requestNote } from '../note-dialog.js';
import { onLiveRefresh } from '../notifications.js';

const me = await guardPage({ roles: ['instructor', 'admin'] });

let requests = [];
let cancellations = [];
let appeals = [];
let cancellationPoints = { cancellation: 0, late_cancellation: 0 };
const list = document.getElementById('request-list');
const onlyMine = document.getElementById('only-mine');
const pageMessage = document.getElementById('page-message');

if (me) init();

async function init() {
  renderTopMenu(me);
  onlyMine.checked = me.role === 'instructor';
  onlyMine.closest('.tool-bar').hidden = me.role !== 'instructor';
  onlyMine.addEventListener('change', () => { render(); renderCancellations(); });
  document.getElementById('cancel-list').addEventListener('click', decideCancellation);
  document.getElementById('appeal-list').addEventListener('click', decideAppeal);
  document.getElementById('refresh').addEventListener('click', () => { hideMessage(pageMessage); load(); });
  list.addEventListener('click', decision);

  await load();
  onLiveRefresh(load); // Refresh the list when new requests arrive.
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function load() {
  const { data, error } = await supabase
    .from('bookings')
    .select(`id, booking_type, session_date, created_at,
      member:profiles!bookings_member_id_fkey (full_name, username, phone),
      class_info:classes (id, name, weekday, class_date, start_time, end_time, capacity, instructor_id,
        instructor:profiles!classes_instructor_id_fkey (full_name))`)
    .eq('status', 'pending')
    .order('created_at', { ascending: true });
  if (error) {
    showPageNotice('Requests could not be loaded. Refresh and try again.', 'error');
    return;
  }
  requests = data;
  render();
  await Promise.all([loadCancellations(), loadAppeals()]);
  updateApprovalBadge();
}

function render() {
  const visible = requests.filter((i) => !onlyMine.checked || i.class_info?.instructor_id === me.id);
  if (visible.length === 0) {
    list.innerHTML = `<li class="empty-list">${onlyMine.checked && requests.length ? 'No pending requests for your classes.' : 'No pending requests.'}</li>`;
    return;
  }
  list.innerHTML = visible.map((i) => {
    const d = i.class_info;
    const typeInfo = i.booking_type === 'weekly'
      ? '<span class="label">Every week</span>'
      : `<span class="label">${escapeHtml(formatDateLong(i.session_date))}</span>`;
    return `
      <li class="list-item">
        <div class="list-item__top">
          <div>
            <div class="list-item__name">${escapeHtml(i.member?.full_name ?? '')}</div>
            <div class="list-item__sub">@${escapeHtml(i.member?.username ?? '')}${i.member?.phone ? ` · ${escapeHtml(i.member.phone)}` : ''}</div>
          </div>
          <div class="labels">${typeInfo}</div>
        </div>
        <div class="list-item__sub" style="margin-top:8px">
          <strong>${escapeHtml(d?.name ?? '')}</strong> · ${d?.class_date ? 'One-time' : `Every ${(WEEKDAYS[d?.weekday] ?? '')}`} ${formatTime(d?.start_time)}–${formatTime(d?.end_time)}
          · Instructor: ${escapeHtml(d?.instructor?.full_name ?? '')} · Capacity ${d?.capacity ?? ''}
        </div>
        <div class="note-row">Request: ${escapeHtml(formatDateTime(i.created_at))}</div>
        <div class="button-group">
          <button type="button" class="button button--success button--small" data-approve="1" data-id="${i.id}">Approve</button>
          <button type="button" class="button button--secondary button--small" data-approve="0" data-id="${i.id}">Reject</button>
        </div>
      </li>`;
  }).join('');
}

async function decision(event) {
  const button = event.target.closest('button[data-approve]');
  if (!button) return;
  const request = requests.find((i) => i.id === button.dataset.id);
  if (!request) return;
  const approve = button.dataset.approve === '1';
  if (!approve && !confirm(`${request.member?.full_name} ’s request be rejected?`)) return;

  hideMessage(pageMessage);
  const undo = setButtonBusy(button, approve ? 'Approving…' : 'Rejecting…');
  const result = await rpc('decide_booking', { p_booking_id: request.id, p_approve: approve });
  undo();
  if (result.error) return showPageNotice(result.error, 'error');

  showPageNotice(approve ? `${request.member?.full_name} was approved.` : 'Request rejected.');
  await load();
}


async function loadCancellations() {
  const { data: types } = await supabase.from('penalty_types').select('code, points').in('code', ['cancellation', 'late_cancellation']);
  (types ?? []).forEach((term) => { cancellationPoints[term.code] = term.points; });
  const { data, error } = await supabase
    .from('cancellation_requests')
    .select(`id, session_date, note, deadline_passed, class_started, created_at,
      member:profiles!cancellation_requests_member_id_fkey (full_name, username, phone),
      class_info:classes (id, name, start_time, end_time, instructor_id, instructor:profiles!classes_instructor_id_fkey (full_name)),
      booking:bookings (booking_type)`)
    .eq('status', 'pending')
    .order('session_date', { ascending: true });
  if (error) {
    showPageNotice('Cancellation requests could not be loaded. Refresh and try again.', 'error');
    return;
  }
  cancellations = data;
  renderCancellations();
}

function renderCancellations() {
  const listEl = document.getElementById('cancel-list');
  const visible = cancellations.filter((term) => !onlyMine.checked || term.class_info?.instructor_id === me.id);
  if (visible.length === 0) {
    listEl.innerHTML = '<li class="empty-list">No pending cancellation requests.</li>';
    return;
  }
  listEl.innerHTML = visible.map((term) => {
    const d = term.class_info;
    const labels = [
      term.booking?.booking_type === 'weekly' ? '<span class="label">Weekly booking · this date only</span>' : '<span class="label">One date</span>',
      term.class_started ? '<span class="label label--warning">📝 Reason after class</span>'
        : term.deadline_passed ? '<span class="label label--error">⏰ Late cancellation request</span>' : '',
    ].join(' ');
    return `
      <li class="list-item">
        <div class="list-item__top">
          <div>
            <div class="list-item__name">${escapeHtml(term.member?.full_name ?? '')}</div>
            <div class="list-item__sub">@${escapeHtml(term.member?.username ?? '')}${term.member?.phone ? ` · ${escapeHtml(term.member.phone)}` : ''}</div>
          </div>
        </div>
        <div class="list-item__sub" style="margin-top:8px">
          <strong>${escapeHtml(d?.name ?? '')}</strong> · ${escapeHtml(formatDateLong(term.session_date))} ${formatTime(d?.start_time)}–${formatTime(d?.end_time)}
          · Instructor: ${escapeHtml(d?.instructor?.full_name ?? '')}
        </div>
        <div class="labels" style="margin-top:6px">${labels}</div>
        <div class="details-text" style="margin-top:8px">💬 ${escapeHtml(term.note)}</div>
        <div class="note-row">Sent: ${escapeHtml(formatDateTime(term.created_at))}</div>
        <div class="button-group">
          ${cancellationButtons(term)}
          <button type="button" class="button button--secondary button--small" data-cancel-approve="0" data-id="${term.id}">Reject</button>
        </div>
      </li>`;
  }).join('');
}

async function decideCancellation(event) {
  const button = event.target.closest('button[data-cancel-approve]');
  if (!button) return;
  const term = cancellations.find((x) => x.id === button.dataset.id);
  if (!term) return;
  const approve = button.dataset.cancelApprove === '1';
  const penalized = approve && button.dataset.penalty === '1';
  let note = null;
  if (approve) {
    const body = term.class_started
      ? `${term.member?.full_name} ’s reason be accepted? The no-show penalty will be removed.`
      : `${term.member?.full_name}’s booking on ${formatDateLong(term.session_date)} be cancelled?${penalized ? ` ${cancellationPoint(term)} penalty points will be added.` : ' No penalty will be added.'}`;
    if (!confirm(body)) return;
  } else {
    note = await requestNote({
      title: 'Reject request',
      description: `${term.member?.full_name} remains booked. You can write an optional explanation.`,
      hint: 'e.g. Your attendance is needed for event preparation.',
      button: 'Reject',
      required: false,
      atMost: 300,
    });
    if (note === null) return;
  }
  hideMessage(pageMessage);
  const undo = setButtonBusy(button, approve ? 'Approving…' : 'Rejecting…');
  const result = await rpc('decide_cancellation_request', { p_request_id: term.id, p_approve: approve, p_note: note || null, p_apply_penalty: penalized });
  undo();
  if (result.error) return showPageNotice(result.error, 'error');
  showPageNotice(approve ? `Cancellation request approved${penalized ? ` (${cancellationPoint(term)} penalty points added)` : ' (without penalty)'}; the member was notified.` : 'Cancellation request rejected; the member remains booked.');
  await load();
}

function cancellationPoint(term) {
  return term.deadline_passed ? cancellationPoints.late_cancellation : cancellationPoints.cancellation;
}

function cancellationButtons(term) {
  const p = cancellationPoint(term);
  return p > 0
    ? `<button type="button" class="button button--success button--small" data-cancel-approve="1" data-penalty="1" data-id="${term.id}">Approve (+${p} points)</button>
          <button type="button" class="button button--secondary button--small" data-cancel-approve="1" data-penalty="0" data-id="${term.id}">Approve without penalty</button>`
    : `<button type="button" class="button button--success button--small" data-cancel-approve="1" data-penalty="0" data-id="${term.id}">Approve</button>`;
}

async function loadAppeals() {
  const { data, error } = await supabase
    .from('penalty_appeals')
    .select(`id, note, created_at,
      member:profiles!penalty_appeals_member_id_fkey (full_name, username),
      penalty:penalties (id, session_date, points, sanction, note_text,
        class_info:classes (name), type_info:penalty_types (name))`)
    .eq('status', 'pending')
    .order('created_at', { ascending: true });
  if (error) {
    showPageNotice('Penalty appeals could not be loaded. Refresh and try again.', 'error');
    return;
  }
  appeals = data;
  renderAppeals();
}

function renderAppeals() {
  const listEl = document.getElementById('appeal-list');
  if (appeals.length === 0) {
    listEl.innerHTML = '<li class="empty-list">No pending penalty appeals.</li>';
    return;
  }
  listEl.innerHTML = appeals.map((i) => {
    const c = i.penalty;
    return `
      <li class="list-item">
        <div class="list-item__top">
          <div>
            <div class="list-item__name">${escapeHtml(i.member?.full_name ?? '')}</div>
            <div class="list-item__sub">@${escapeHtml(i.member?.username ?? '')}</div>
          </div>
          <div class="labels"><span class="label label--penalty">${c?.points ?? 0} points</span></div>
        </div>
        <div class="list-item__sub" style="margin-top:8px">
          <strong>${escapeHtml(c?.type_info?.name ?? '')}</strong> · ${c?.class_info ? `${escapeHtml(c.class_info.name)} · ` : ''}${c?.session_date ? escapeHtml(formatDateLong(c.session_date)) : ''}
          ${c?.sanction ? ` · Consequence: ${escapeHtml(c.sanction)}` : ''}${c?.note_text ? ` · Note: ${escapeHtml(c.note_text)}` : ''}
        </div>
        <div class="details-text" style="margin-top:8px">💬 ${escapeHtml(i.note)}</div>
        <div class="note-row">Sent: ${escapeHtml(formatDateTime(i.created_at))}</div>
        <div class="button-group">
          <button type="button" class="button button--success button--small" data-appeal-approve="1" data-id="${i.id}">Accept (remove penalty)</button>
          <button type="button" class="button button--secondary button--small" data-appeal-approve="0" data-id="${i.id}">Reject (keep penalty)</button>
        </div>
      </li>`;
  }).join('');
}

async function decideAppeal(event) {
  const button = event.target.closest('button[data-appeal-approve]');
  if (!button) return;
  const i = appeals.find((x) => x.id === button.dataset.id);
  if (!i) return;
  const approve = button.dataset.appealApprove === '1';
  let note = null;
  if (approve) {
    if (!confirm(`${i.member?.full_name} ’s appeal be accepted? ${i.penalty?.points} penalty points will be removed.`)) return;
  } else {
    note = await requestNote({
      title: 'Reject appeal',
      description: `${i.member?.full_name} ’s penalty remains. You can write an optional explanation.`,
      hint: 'e.g. The check-in record shows a late arrival.',
      button: 'Reject',
      required: false,
      atMost: 300,
    });
    if (note === null) return;
  }
  hideMessage(pageMessage);
  const undo = setButtonBusy(button, approve ? 'Accepting…' : 'Rejecting…');
  const result = await rpc('decide_penalty_appeal', { p_appeal_id: i.id, p_approve: approve, p_note: note || null });
  undo();
  if (result.error) return showPageNotice(result.error, 'error');
  showPageNotice(approve ? 'Appeal accepted; penalty removed and member notified.' : 'Appeal rejected; penalty remains and member notified.');
  await load();
}
