import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, showPageNotice, renderTopMenu, whatsappNotice } from '../ui.js';
import {
  formatDateTime, getSettings, today, classEmoji, addDays, instructorWhatsappLink, cancellationRuleText, rpc, formatTime,
  formatDateShort, formatDateLong,
} from '../class-helpers.js';
import { buildCalendar } from '../calendar.js';
import { personHtml, avatarStackHtml } from '../avatar.js';
import { requestNote } from '../note-dialog.js';
import { onLiveRefresh } from '../notifications.js';
import { supabase } from '../supabase.js';

const MAX_DAYS = 62;

const me = await guardPage({ roles: ['member'] });
let setting;
let calendar;
let expanded = null;
const people = new Map();       // "classId|session_date" → [{ member_id, full_name }]
const waitlistPositions = new Map();       // "classId|session_date" → waitlist position

const dialog = document.getElementById('session-dialog');
const pageMessage = document.getElementById('page-message');
const key = (o) => `${o.class_id}|${o.session_date}`;
const passed = (o) => new Date(o.starts_at).getTime() <= Date.now();
const closed = (o) => o.capacity === 0;
const full = (o) => o.capacity > 0 && o.occupancy >= o.capacity;
const myTurn = (o) => waitlistPositions.get(key(o)) ?? null;
const booked_count = (o) => o.booking_status === 'approved' && !o.cannot_attend;

if (me) init();

async function init() {
  renderTopMenu(me);
  const settingsPromise = getSettings(); // loaded in parallel with the calendar request below
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
  document.getElementById('sd-buttons').addEventListener('click', performAction);

  calendar = buildCalendar(document.getElementById('calendar'), {
    firstWeek: today(),
    lastWeek: addDays(today(), MAX_DAYS),
    load,
    block,
    click: openDialog,
  });

  const requested = new URLSearchParams(window.location.search).get('date');
  await calendar.redirect(/^\d{4}-\d{2}-\d{2}$/.test(requested ?? '') ? requested : today());
  setting = await settingsPromise;
  document.getElementById('rule-text').textContent =
    `Tap a class to book weekly or for one date. Your instructor or administrator will approve it. If you cannot attend, send a cancellation note before ${cancellationRuleText(setting)}).`;
  onLiveRefresh(() => calendar.refresh()); // Refresh the calendar when a request is approved or rejected.

  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function load(start, end) {
  const [o, attendees, w] = await Promise.all([
    rpc('session_list', { p_start_date: start, p_end_date: end }),
    rpc('session_roster', { p_start_date: start, p_end_date: end }),
    supabase.from('waitlist').select('class_id, session_date, position')
      .eq('member_id', me.id).eq('status', 'waiting').gte('session_date', start).lte('session_date', end),
  ]);
  if (o.error) {
    showPageNotice(o.error, 'error');
    return [];
  }
  waitlistPositions.clear();
  (w.data ?? []).forEach((x) => waitlistPositions.set(`${x.class_id}|${x.session_date}`, x.position));
  people.clear();
  (attendees.data ?? []).forEach((x) => {
    const a = `${x.class_id}|${x.session_date}`;
    if (!people.has(a)) people.set(a, []);
    people.get(a).push(x);
  });
  return o.data;
}

function block(o) {
  const mine = booked_count(o);
  const pending = o.booking_status === 'pending';
  const className = [mine ? 'mine' : pending ? 'pending' : (full(o) || closed(o)) ? 'full' : '', passed(o) ? 'passed' : ''].join(' ');
  const request = o.cancellation_request_status === 'pending' ? ' 🙅' : '';
  return {
    className,
    top: `${formatTime(o.start_time)}${mine ? ' ✓' : pending ? ' ⏳' : myTurn(o) ? ` #${myTurn(o)}` : ''}${request}`,
    name: `${classEmoji(o.class_name)}<span class="long"> ${escapeHtml(o.class_name)}</span>`,
    bottom: mine ? `${o.occupancy}/${o.capacity || '–'}` : closed(o) ? '🔒' : full(o) ? 'Full' : `${o.occupancy}/${o.capacity}`,
  };
}

// Class details dialog
function openDialog(o) {
  expanded = o;
  hideMessage(document.getElementById('sd-message'));
  const now = Date.now();
  const cancellationOpen = now <= new Date(o.cancel_deadline_at).getTime();
  const attendees = people.get(key(o)) ?? [];

  document.getElementById('sd-date').textContent = formatDateLong(o.session_date);
  document.getElementById('sd-title').innerHTML =
    `${classEmoji(o.class_name)} ${escapeHtml(o.class_name)}${o.one_off ? ' <span class="label">One-time</span>' : ''}`;

  let status = '';
  if (passed(o)) status = '<span class="label label--inactive">Past</span>';
  else if (o.booking_status === 'pending') status = '<span class="label label--warning">⏳ Pending approval</span>';
  else if (o.booking_status === 'approved' && o.cannot_attend) status = '<span class="label label--inactive">You are not attending this week</span>';
  else if (o.booking_status === 'approved') status = `<span class="label label--success">✓ ${o.booking_type === 'weekly' ? 'Booked weekly' : 'Booked'}</span>`;
  else if (myTurn(o)) status = `<span class="label label--warning">On waitlist (#${myTurn(o)})</span>`;
  else if (closed(o)) status = '<span class="label label--inactive">🔒 Member booking closed</span>';
  else if (full(o)) status = '<span class="label label--error">Full</span>';
  if (o.cancellation_request_status === 'pending') status += ' <span class="label label--warning">🙅 Cancellation request pending approval</span>';
  else if (o.cancellation_request_status === 'rejected') status += ' <span class="label label--error">Cancellation request rejected</span>';

  document.getElementById('sd-info').innerHTML = `
    <div>🕒 <b>${formatTime(o.start_time)} – ${formatTime(o.end_time)}</b></div>
    <div>🧑‍🏫 Instructor: ${escapeHtml(o.instructor_name)}</div>
    <div>👥 ${o.capacity > 0 ? `${o.occupancy}/${o.capacity}` : o.occupancy} people ${avatarStackHtml(attendees, 6, 22)}</div>
    ${o.details ? `<div class="details-text">📋 ${escapeHtml(o.details)}</div>` : ''}
    ${status ? `<div>${status}</div>` : ''}`;

  // Buttons
  const d = (action, body, className = 'button--secondary') =>
    `<button type="button" class="button ${className} button--small" data-action="${action}">${body}</button>`;
  let buttons = '';
  let noteText = '';
  const approved = o.booking_status === 'approved' && !o.cannot_attend;

  if (o.cancellation_request_status === 'pending') {
    buttons = d('withdraw-request', 'Withdraw request');
    noteText = 'Your request was sent for review. You will be notified of the decision.';
  } else if (passed(o)) {
    if (approved) noteText = 'The class has passed. You can appeal any penalty on My penalty points.';
  } else if (o.booking_status === 'pending') {
    buttons = d('withdraw', 'Withdraw request');
  } else if (o.booking_status === 'approved' && o.cannot_attend) {
    buttons = d('undo', '👍 I am attending (undo)', '');
  } else if (o.booking_status === 'approved') {
    buttons = d('cannot-attend', '🙅 Cannot attend', 'button--danger');
    noteText = cancellationOpen
      ? `Write a short note to request cancellation. Your instructor will review it. The on-time deadline is ${formatDateTime(o.cancel_deadline_at)}.`
      : '⏰ The cancellation deadline has passed. You can still send a request for your instructor to review.';
  } else if (myTurn(o)) {
    buttons = d('waitlist-leave', `On waitlist (#${myTurn(o)}) · Leave`);
    noteText = 'You will be notified and a booking request created if a spot opens up.';
  } else if (closed(o)) {
    noteText = 'Member booking is closed for this class; your instructor can add you directly.';
  } else if (full(o)) {
    buttons = d('waitlist-join', 'Join waitlist', '');
    noteText = 'This class is full. Join the waitlist to be offered a spot if one opens.';
  } else if (o.one_off) {
    buttons = d('single', '✓ Book', '');
  } else {
    buttons = d('weekly', '🔁 Book every week', '') + d('single', `Only ${escapeHtml(formatDateShort(o.session_date))}`);
  }
  document.getElementById('sd-buttons').innerHTML = buttons;
  document.getElementById('sd-note').textContent = noteText;

  // Who is attending?
  document.getElementById('sd-person-title').textContent = `Who is attending? (${attendees.length})`;
  document.getElementById('sd-people').innerHTML = attendees.length
    ? `<div class="person-grid">${attendees.map((x) => personHtml(x.member_id, x.member_id === me.id ? `${x.full_name} (you)` : x.full_name)).join('')}</div>`
    : '<p class="muted">No one is booked yet.</p>';

  dialog.showModal();
}

async function performAction(event) {
  const button = event.target.closest('button[data-action]');
  if (!button || !expanded) return;
  const o = expanded;
  const message = document.getElementById('sd-message');
  hideMessage(message);
  hideMessage(pageMessage);

  const action = button.dataset.action;
  let result;
  let success = '';
  let whatsapp = false;

  if (action === 'cannot-attend') {
    const note = await requestNote({
      title: '🙅 Cannot attend',
      description: `${o.class_name} · ${formatDateLong(o.session_date)} ${formatTime(o.start_time)}. Your instructor and administrators will read your note and decide.`,
      hint: 'e.g. I am sick. At least three characters.',
      button: 'Send request',
    });
    if (note === null) return;
    const s = await rpc('submit_cancellation_request', { p_class_id: o.class_id, p_session_date: o.session_date, p_note: note });
    if (s.error) return showMessage(message, s.error);
    dialog.close();
    await calendar.refresh();
    const instructorLink = await instructorWhatsappLink(o.booking_id, { name: o.class_name, session_date: o.session_date, start_time: o.start_time }, me.full_name);
    return whatsappNotice(setting.whatsapp_link, instructorLink,
      '<strong>📨 Cancellation request sent.</strong> You will be notified when your instructor decides. You can also contact them on WhatsApp.');
  }
  if (action === 'withdraw-request') {
    if (!confirm('Withdraw your cancellation request? Your booking will remain.')) return;
    const undo = setButtonBusy(button, 'Withdrawing…');
    const s = await rpc('withdraw_cancellation_request', { p_request_id: o.cancellation_request_id });
    undo();
    if (s.error) return showMessage(message, s.error);
    dialog.close();
    await calendar.refresh();
    return showPageNotice('Cancellation request withdrawn; your booking remains.');
  }

  if (action === 'weekly') {
    const undo = setButtonBusy(button, 'Sending…');
    result = await rpc('request_booking', { p_class_id: o.class_id, p_booking_type: 'weekly', p_session_date: null });
    undo();
    success = '📨 Request sent. You will be notified after review.';
    if (result.data?.full) return handleFull(result.data, o, message);
  } else if (action === 'single') {
    const undo = setButtonBusy(button, 'Sending…');
    result = await rpc('request_booking', { p_class_id: o.class_id, p_booking_type: 'single', p_session_date: o.session_date });
    undo();
    success = '📨 Request sent. You will be notified after review.';
    if (result.data?.full) return handleFull(result.data, o, message);
  } else if (action === 'waitlist-join') {
    return joinWaitlist(o, message, button);
  } else if (action === 'waitlist-leave') {
    const undo = setButtonBusy(button, 'Leaving…');
    result = await rpc('waitlist_leave', { p_class_id: o.class_id, p_session_date: o.session_date });
    undo();
    success = 'You left the waitlist.';
  } else if (action === 'withdraw') {
    if (!confirm('Withdraw your booking request?')) return;
    const undo = setButtonBusy(button, 'Withdrawing…');
    result = await rpc('cancel_booking', { p_booking_id: o.booking_id });
    undo();
    success = 'Your request was withdrawn.';
  } else if (action === 'cancel') {
    if (!confirm(`${formatDateLong(o.session_date)} booking for “${o.class_name}” be cancelled?`)) return;
    const undo = setButtonBusy(button, 'Cancelling…');
    result = await rpc('cancel_booking', { p_booking_id: o.booking_id });
    undo();
    whatsapp = result.data === true;
  } else if (action === 'cannot_attend') {
    if (!confirm(`${formatDateLong(o.session_date)} date, “${o.class_name}” — send an absence notice? Your weekly booking will continue.`)) return;
    const undo = setButtonBusy(button, 'Saving…');
    result = await rpc('cannot_attend_this_week', { p_booking_id: o.booking_id, p_session_date: o.session_date });
    undo();
    whatsapp = !result.error;
  } else if (action === 'undo') {
    const undo = setButtonBusy(button, 'Saving…');
    result = await rpc('undo_cannot_attend', { p_booking_id: o.booking_id, p_session_date: o.session_date });
    undo();
    success = '👍 You are attending this week.';
  }

  if (result?.error) {
    showMessage(message, result.error);
    return;
  }
  dialog.close();
  await calendar.refresh();
  if (whatsapp) {
    const instructorLink = await instructorWhatsappLink(o.booking_id, { name: o.class_name, session_date: o.session_date, start_time: o.start_time }, me.full_name);
    whatsappNotice(setting.whatsapp_link, instructorLink);
  } else if (success) {
    showPageNotice(success);
  }
}

// request_booking returns { id, full, message }; when the class is full, offer the waitlist.
async function handleFull(result, o, message) {
  if (!result.full) return;
  if (!confirm('This class is full. Join the waitlist?')) {
    showMessage(message, result.message ?? 'This class is full.', 'info');
    return;
  }
  await joinWaitlist(o, message);
}

async function joinWaitlist(o, message, button = null) {
  const undo = button ? setButtonBusy(button, 'Joining…') : () => {};
  const s = await rpc('waitlist_join', { p_class_id: o.class_id, p_session_date: o.session_date });
  undo();
  if (s.error) return showMessage(message, s.error);
  dialog.close();
  await calendar.refresh();
  showPageNotice(`You are on the waitlist at position #${s.data?.position ?? '?'}. We will notify you if a spot opens.`);
}
