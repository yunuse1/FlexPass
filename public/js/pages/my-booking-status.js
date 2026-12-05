import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { onLiveRefresh, markAsRead } from '../notifications.js';
import { requestNote } from '../note-dialog.js';
import { setButtonBusy, escapeHtml, hideMessage, showPageNotice, renderTopMenu, whatsappNotice } from '../ui.js';
import {
  formatDateTime, getSettings, today, WEEKDAYS, addDays, instructorWhatsappLink, cancellationRuleText, rpc, formatTime, formatDateLong,
} from '../class-helpers.js';

const me = await guardPage({ roles: ['member'] });

let bookings = [];
let instructorNames = new Map();
let requests = new Map();
let tab = 'pending';
let setting;

const list = document.getElementById('booking-list');
const pageMessage = document.getElementById('page-message');

if (me) init();

async function init() {
  renderTopMenu(me);
  setting = await getSettings();

  document.querySelectorAll('[data-tab]').forEach((b) => b.addEventListener('click', () => {
    tab = b.dataset.tab;
    document.querySelectorAll('[data-tab]').forEach((x) => x.setAttribute('aria-selected', String(x === b)));
    render();
  }));
  list.addEventListener('click', performAction);

  await load();
  showRejectionBox();
  onLiveRefresh(() => { load(); showRejectionBox(); });
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function showRejectionBox() {
  const box = document.getElementById('rejected-box');
  const { data } = await supabase
    .from('notifications')
    .select('id, body')
    .eq('type', 'rejected')
    .eq('is_read', false)
    .order('created_at', { ascending: false });
  if (!data || data.length === 0) {
    box.hidden = true;
    return;
  }
  box.innerHTML = `
    <strong>${data.length === 1 ? 'One of your requests was rejected' : `${data.length} of your requests were rejected`}</strong>
    <ul style="margin:8px 0 12px;padding-left:20px">${data.map((b) => `<li>${escapeHtml(b.body)}</li>`).join('')}</ul>
    <button type="button" class="button button--small button--secondary" id="rejected-ok">OK</button>`;
  box.hidden = false;
  document.getElementById('rejected-ok').addEventListener('click', async () => {
    box.hidden = true;
    await markAsRead(data.map((b) => b.id));
  });
}

async function load() {
  const [booking, o] = await Promise.all([
    supabase
      .from('bookings')
      .select('id, class_id, booking_type, session_date, start_date, status, created_at, decided_at, cancelled_at, class_info:classes (name, weekday, class_date, start_time, end_time, active)')
      .eq('member_id', me.id)
      .order('created_at', { ascending: false })
      .limit(100),
    rpc('session_list', { p_start_date: today(), p_end_date: addDays(today(), 6) }),
  ]);
  if (booking.error) {
    showPageNotice('Bookings could not be loaded. Refresh and try again.', 'error');
    return;
  }
  bookings = booking.data;
  const { data: term } = await supabase
    .from('cancellation_requests')
    .select('id, class_id, session_date, status')
    .in('status', ['pending', 'rejected'])
    .order('created_at', { ascending: false });
  requests = new Map();
  (term ?? []).forEach((x) => { if (!requests.has(`${x.class_id}|${x.session_date}`)) requests.set(`${x.class_id}|${x.session_date}`, x); });
  instructorNames = new Map((o.data ?? []).map((x) => [x.class_id, x.instructor_name]));
  render();
}

function sessionTime(session_date, time) {
  return new Date(`${session_date}T${formatTime(time)}:00+03:00`).getTime();
}
function cancellationDeadline(session_date) {
  return new Date(`${addDays(session_date, -Number(setting.cancel_days_before))}T${formatTime(setting.cancel_cutoff_time)}:00+03:00`).getTime();
}

function group(booking) {
  const now = Date.now();
  const oneOffPassed = booking.booking_type === 'single' && booking.class_info && sessionTime(booking.session_date, booking.class_info.start_time) <= now;
  if (booking.status === 'pending') return oneOffPassed ? 'history' : 'pending';
  if (booking.status === 'approved') return oneOffPassed ? 'history' : 'approved';
  return 'history';
}

function render() {
  const visible = bookings.filter((booking) => group(booking) === tab);
  if (visible.length === 0) {
    const empty = {
      pending: 'No pending requests.',
      approved: 'No approved bookings.',
      history: 'No past bookings.',
    }[tab];
    list.innerHTML = `<li class="empty-list">${empty}</li>`;
    return;
  }
  list.innerHTML = visible.map(card).join('');
}

function card(booking) {
  const classInfo = booking.class_info;
  const name = classInfo ? escapeHtml(classInfo.name) : 'Removed class';
  const timeText = !classInfo ? ''
    : classInfo.class_date ? `One-time · ${formatTime(classInfo.start_time)} – ${formatTime(classInfo.end_time)}`
    : `Every ${WEEKDAYS[classInfo.weekday]} ${formatTime(classInfo.start_time)} – ${formatTime(classInfo.end_time)}`;
  const instructor = instructorNames.get(booking.class_id);
  const typeInfo = booking.booking_type === 'weekly'
    ? `Every week${booking.start_date ? ` · from ${escapeHtml(formatDateLong(booking.start_date))}` : ''}`
    : escapeHtml(formatDateLong(booking.session_date));

  let label;
  let button = '';
  let noteText = '';
  const now = Date.now();

  if (booking.status === 'pending') {
    if (group(booking) === 'history') {
      label = '<span class="label label--inactive">Past</span>';
    } else {
      label = '<span class="label label--warning">Pending approval</span>';
      button = `<button type="button" class="button button--secondary button--small" data-action="withdraw" data-id="${booking.id}">Withdraw request</button>`;
    }
  } else if (booking.status === 'approved') {
    label = '<span class="label label--success">Approved</span>';
    if (group(booking) === 'approved' && booking.booking_type === 'weekly') {
      button = `<button type="button" class="button button--danger button--small" data-action="leave" data-id="${booking.id}">Leave weekly booking</button>`;
      noteText = 'If you cannot attend one week, select that date on Classes and send an absence note for your instructor to review.';
    } else if (group(booking) === 'approved') {
      const term = requests.get(`${booking.class_id}|${booking.session_date}`);
      if (term?.status === 'pending') {
        label += ' <span class="label label--warning">🙅 Cancellation request pending approval</span>';
        button = `<button type="button" class="button button--secondary button--small" data-action="withdraw-request" data-id="${booking.id}" data-request="${term.id}">Withdraw request</button>`;
      } else {
        if (term?.status === 'rejected') label += ' <span class="label label--error">Cancellation request rejected</span>';
        button = `<button type="button" class="button button--danger button--small" data-action="request" data-id="${booking.id}">🙅 Cannot attend</button>`;
        noteText = now <= cancellationDeadline(booking.session_date)
          ? `Write a note to request cancellation. Your instructor will review it. On-time deadline: ${cancellationRuleText(setting)}.`
          : '⏰ The cancellation deadline has passed. You can still send a request for your instructor to review.';
      }
    } else {
      label = '<span class="label label--inactive">Completed</span>';
    }
  } else if (booking.status === 'rejected') {
    label = '<span class="label label--error">Rejected</span>';
  } else {
    label = '<span class="label label--inactive">Cancelled</span>';
  }

  const timeline = booking.status === 'cancelled' && booking.cancelled_at
    ? `Cancelled: ${escapeHtml(formatDateTime(booking.cancelled_at))}`
    : booking.decided_at ? `Decision: ${escapeHtml(formatDateTime(booking.decided_at))}` : `Request: ${escapeHtml(formatDateTime(booking.created_at))}`;

  return `
    <li class="list-item">
      <div class="list-item__top">
        <div>
          <div class="list-item__name">${name}</div>
          <div class="list-item__sub">${escapeHtml(timeText)}${instructor ? ` · Instructor: ${escapeHtml(instructor)}` : ''}</div>
          <div class="list-item__sub">${typeInfo}</div>
        </div>
        <div class="labels">${label}</div>
      </div>
      <div class="note-row">${timeline}</div>
      ${noteText ? `<div class="note-row">${noteText}</div>` : ''}
      ${button ? `<div class="button-group">${button}</div>` : ''}
    </li>`;
}

async function performAction(event) {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const booking = bookings.find((x) => x.id === button.dataset.id);
  if (!booking) return;
  hideMessage(pageMessage);

  if (button.dataset.action === 'request') {
    const note = await requestNote({
      title: '🙅 Cannot attend',
      description: `${booking.class_info?.name ?? 'Class'} · ${formatDateLong(booking.session_date)}. Your instructor and administrators will read your note and decide.`,
      hint: 'e.g. I am sick. At least three characters.',
      button: 'Send request',
    });
    if (note === null) return;
    const s = await rpc('submit_cancellation_request', { p_class_id: booking.class_id, p_session_date: booking.session_date, p_note: note });
    if (s.error) return showPageNotice(s.error, 'error');
    await load();
    const classInfo = { name: booking.class_info?.name ?? '', weekday: booking.class_info?.weekday, start_time: booking.class_info?.start_time, session_date: booking.session_date };
    const instructorLink = await instructorWhatsappLink(booking.id, classInfo, me.full_name);
    return whatsappNotice(setting.whatsapp_link, instructorLink,
      '<strong>📨 Cancellation request sent.</strong> You will be notified when your instructor decides. You can also contact them on WhatsApp.');
  }
  if (button.dataset.action === 'withdraw-request') {
    if (!confirm('Withdraw your cancellation request? Your booking will remain.')) return;
    const s = await rpc('withdraw_cancellation_request', { p_request_id: button.dataset.request });
    if (s.error) return showPageNotice(s.error, 'error');
    await load();
    return showPageNotice('Cancellation request withdrawn; your booking remains.');
  }

  const questions = {
    'withdraw': 'Withdraw your booking request?',
    cancel: 'Cancel your booking?',
    leave: 'Leaving this weekly booking removes you from every week. If the next class is past the cancellation deadline, penalty points may apply. Continue?',
  };
  if (!confirm(questions[button.dataset.action])) return;

  const undo = setButtonBusy(button, 'Processing…');
  const result = await rpc('cancel_booking', { p_booking_id: booking.id });
  undo();
  if (result.error) return showPageNotice(result.error, 'error');

  await load();
  if (result.data === true) {
    const classInfo = { name: booking.class_info?.name ?? '', weekday: booking.class_info?.weekday, start_time: booking.class_info?.start_time, session_date: booking.booking_type === 'single' ? booking.session_date : null };
    const instructorLink = await instructorWhatsappLink(booking.id, classInfo, me.full_name);
    whatsappNotice(setting.whatsapp_link, instructorLink);
  } else {
    showPageNotice('Your request was withdrawn.');
  }
}
