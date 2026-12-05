import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, updateApprovalBadge, showPageNotice, renderTopMenu } from '../ui.js';
import { formatDateTime, today, classEmoji, WEEKDAYS, addDays, rpc, formatTime, formatDateShort, formatDateLong } from '../class-helpers.js';
import { getActiveMembers, memberPicker } from '../member-picker.js';
import { openAddParticipantDialog, addMembersToClass } from '../add-participants.js';
import { buildCalendar } from '../calendar.js';
import { avatarHtml } from '../avatar.js';

const me = await guardPage({ roles: ['instructor', 'admin'] });

let classTypes = [];

let classes = [];
let instructors = [];
let editing = null;
let newPicker = null;
let currentParticipants = [];
let calendar = null;
let openSession = null;
let openParticipants = [];
let pendingRequests = [];
let completedLoaded = false;
let completedItems = [];
const sessionDialog = document.getElementById('session-dialog');

const list = document.getElementById('class-list');
const showInactive = document.getElementById('show-inactive');
const dialog = document.getElementById('class-dialog');
const form = document.getElementById('class-form');
const formMessage = document.getElementById('class-message');
const pageMessage = document.getElementById('page-message');

if (me) init();

async function init() {
  renderTopMenu(me);
  const { data: types, error: typeError } = await supabase.from('class_types').select('name, emoji, color, active').order('sort').order('name');
  if (typeError) showPageNotice('Class types could not be loaded.', 'error');
  classTypes = types ?? [];
  form.weekday.innerHTML = WEEKDAYS.slice(1).map((g, i) => `<option value="${i + 1}">${g}</option>`).join('');
  form.repeat.addEventListener('change', updateRepeatFields);
  document.getElementById('add-participant-button').addEventListener('click', addParticipant);
  document.getElementById('current-participants').addEventListener('click', removeParticipant);

  document.getElementById('new-class').addEventListener('click', () => openDialog(null));
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
  showInactive.addEventListener('change', render);
  form.addEventListener('submit', save);
  list.addEventListener('click', handleListAction);

  // Tabs
  const tabs = {
    calendar: document.getElementById('tab-calendar'),
    list: document.getElementById('tab-list'),
    completed: document.getElementById('tab-completed'),
  };
  const openTab = (name) => {
    Object.entries(tabs).forEach(([k, b]) => b.setAttribute('aria-selected', String(k === name)));
    document.getElementById('calendar-tab').hidden = name !== 'calendar';
    document.getElementById('list-tab').hidden = name !== 'list';
    document.getElementById('completed-tab').hidden = name !== 'completed';
  };
  tabs.calendar.addEventListener('click', () => openTab('calendar'));
  tabs.list.addEventListener('click', () => openTab('list'));
  tabs.completed.addEventListener('click', () => {
    openTab('completed');
    if (!completedLoaded) loadCompleted();
  });
  document.getElementById('comp-start').value = addDays(today(), -30);
  document.getElementById('comp-end').value = today();
  document.getElementById('comp-form').addEventListener('submit', (event) => {
    event.preventDefault();
    loadCompleted();
  });
  document.getElementById('comp-list').addEventListener('click', completedAction);
  document.getElementById('at-details-field').addEventListener('click', handleSessionAction);
  document.getElementById('at-note-field').addEventListener('click', handleSessionAction);

  calendar = buildCalendar(document.getElementById('calendar'), {
    load: async (start, end) => {
      const [o, b] = await Promise.all([
        rpc('session_list', { p_start_date: start, p_end_date: end }),
        getPending(),
      ]);
      if (o.error) showPageNotice(o.error, 'error');
      pendingRequests = b;
      return o.data ?? [];
    },
    block: (o) => {
      const full = o.capacity > 0 && o.occupancy >= o.capacity;
      const passed = new Date(o.starts_at).getTime() <= Date.now();
      const pending = sessionPending(o).length;
      return {
        className: `${full ? 'full' : ''} ${passed ? 'passed' : ''}`,
        top: formatTime(o.start_time),
        name: `${classEmoji(o.class_name)}<span class="long"> ${escapeHtml(o.class_name)} · ${escapeHtml(o.instructor_name.split(' ')[0])}</span>`,
        bottom: o.capacity > 0 ? `${o.occupancy}/${o.capacity}` : `${o.occupancy} people 🔒`,
        mark: pending ? `<span class="yellow-dot" title="${pending} pending requests">${pending}</span>` : '',
      };
    },
    click: openSessionDialog,
    description: '<span><i></i>Open</span><span><i class="full"></i>Full</span><span><i class="yellow"></i>Pending requests</span><span>Tap a class for details</span>',
  });
  sessionDialog.querySelector('[data-close]').addEventListener('click', () => sessionDialog.close());
  document.getElementById('at-buttons').addEventListener('click', handleSessionAction);
  document.getElementById('at-people').addEventListener('click', handleSessionAction);
  document.getElementById('at-pending-list').addEventListener('click', handleSessionAction);

  await load();
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function getPending() {
  const { data } = await supabase
    .from('bookings')
    .select('id, class_id, booking_type, session_date, member_id, member:profiles!bookings_member_id_fkey (full_name)')
    .eq('status', 'pending');
  return data ?? [];
}

// Pending requests for this session:
function sessionPending(o) {
  const passed = new Date(o.starts_at).getTime() <= Date.now();
  return pendingRequests.filter((k) => k.class_id === o.class_id &&
    (k.booking_type === 'single' ? k.session_date === o.session_date : !passed));
}

function renderPending() {
  const list = sessionPending(openSession);
  document.getElementById('at-pending').hidden = list.length === 0;
  document.getElementById('at-pending-list').innerHTML = list.map((k) => `
    <li>
      <span class="person">${avatarHtml(k.member_id, k.member?.full_name, 30)}
        <span>${escapeHtml(k.member?.full_name ?? '')} <span class="muted">· ${k.booking_type === 'weekly' ? 'every week' : 'this date only'}</span></span></span>
      <span class="button-group" style="margin:0;flex-wrap:nowrap">
        <button type="button" class="button button--success button--small" data-action="approve" data-booking="${k.id}">Approve</button>
        <button type="button" class="button button--secondary button--small" data-action="reject" data-booking="${k.id}">Reject</button>
      </span>
    </li>`).join('');
}

async function openSessionDialog(o) {
  openSession = o;
  const passed = new Date(o.starts_at).getTime() <= Date.now();
  const full = o.capacity > 0 && o.occupancy >= o.capacity;
  hideMessage(document.getElementById('at-message'));

  document.getElementById('at-date').textContent = formatDateLong(o.session_date);
  document.getElementById('at-title').innerHTML =
    `${classEmoji(o.class_name)} ${escapeHtml(o.class_name)} <span class="label">${o.one_off ? 'One-time' : 'Every week'}</span>`;
  document.getElementById('at-info').innerHTML = `
    <div>🕒 <b>${formatTime(o.start_time)} – ${formatTime(o.end_time)}</b></div>
    <div>🧑‍🏫 Instructor: ${escapeHtml(o.instructor_name)}</div>
    <div>👥 <span class="${full ? 'occupancy--full' : ''}">${o.capacity > 0 ? `${o.occupancy}/${o.capacity} people` : `${o.occupancy} people · 🔒 closed to member booking`}${full ? ' · Full' : ''}</span></div>
    ${passed ? '<div><span class="label label--inactive">Past</span></div>' : ''}`;
  document.getElementById('at-buttons').innerHTML = `
    ${passed ? '' : `<button type="button" class="button button--small" data-action="add" ${full ? 'disabled' : ''}>+ Add participant</button>`}
    <button type="button" class="button button--secondary button--small" data-action="edit">✏️ Edit class</button>`;

  const ul = document.getElementById('at-people');
  ul.innerHTML = '<li class="muted">Loading…</li>';
  renderPending();
  renderDetails();
  sessionDialog.showModal();
  await Promise.all([showParticipants(), loadInstructorNote()]);
}

async function showParticipants() {
  const o = openSession;
  const passed = new Date(o.starts_at).getTime() <= Date.now();
  const ul = document.getElementById('at-people');
  const { data, error } = await rpc('session_participants', { p_class_id: o.class_id, p_session_date: o.session_date });
  if (error) {
    ul.innerHTML = `<li class="muted">${escapeHtml(error)}</li>`;
    return;
  }
  openParticipants = data;
  document.getElementById('at-person-title').textContent = `Participants (${data.filter((x) => !x.cannot_attend).length})`;
  ul.innerHTML = data.length === 0
    ? '<li class="muted">No approved participants for this class.</li>'
    : data.map((x) => `
      <li class="${x.cannot_attend ? 'muted' : ''}">
        <span class="person">${avatarHtml(x.member_id, x.full_name, 30)}
          <span>${x.cannot_attend ? `<s>${escapeHtml(x.full_name)}</s> · not attending this week` : escapeHtml(x.full_name)}
            <span class="muted">${x.booking_type === 'weekly' ? '· every week' : ''}</span>
            ${passed && x.attended ? '<span class="label label--success">Attended</span>' : ''}</span></span>
        ${passed || x.cannot_attend ? '' : `<button type="button" class="button button--secondary button--small" data-action="remove" data-booking="${x.booking_id}">Remove</button>`}
      </li>`).join('');
}

async function handleSessionAction(event) {
  const button = event.target.closest('button[data-action]');
  if (!button || !openSession) return;
  const o = openSession;
  const message = document.getElementById('at-message');
  hideMessage(message);

  if (button.dataset.action === 'approve' || button.dataset.action === 'reject') {
    const approve = button.dataset.action === 'approve';
    const k = pendingRequests.find((x) => x.id === button.dataset.booking);
    if (!approve && !confirm(`${k?.member?.full_name ?? 'Member'} request be rejected?`)) return;
    const undo = setButtonBusy(button, approve ? 'Approving…' : 'Rejecting…');
    const { error } = await rpc('decide_booking', { p_booking_id: button.dataset.booking, p_approve: approve });
    undo();
    if (error) return showMessage(message, error);
    await calendar.refresh();
    openSession = calendar.session(`${o.class_id}|${o.session_date}`) ?? o;
    renderPending();
    await showParticipants();
    updateApprovalBadge();
    showMessage(message, approve ? `✓ ${k?.member?.full_name ?? 'Member'} was approved.` : 'Request rejected.', 'success');
    return;
  }

  if (button.dataset.action === 'details-save') {
    const undo = setButtonBusy(button, 'Saving…');
    const { error } = await rpc('save_session_details', {
      p_class_id: o.class_id, p_session_date: o.session_date, p_details: document.getElementById('at-details-input').value,
    });
    undo();
    if (error) return showMessage(message, error);
    await calendar.refresh();
    openSession = calendar.session(`${o.class_id}|${o.session_date}`) ?? o;
    renderDetails();
    return showMessage(message, '✓ Details for this date saved.', 'success');
  }

  if (button.dataset.action === 'save-note') {
    const undo = setButtonBusy(button, 'Saving…');
    const { error } = await rpc('save_instructor_note', {
      p_class_id: o.class_id, p_session_date: o.session_date, p_note: document.getElementById('at-note-input').value,
    });
    undo();
    if (error) return showMessage(message, error);
    await loadInstructorNote();
    return showMessage(message, '🔒 Instructor note saved.', 'success');
  }

  if (button.dataset.action === 'edit') {
    const classInfo = classes.find((d) => d.id === o.class_id);
    sessionDialog.close();
    if (classInfo) openDialog(classInfo);
    return;
  }

  if (button.dataset.action === 'add') {
    openAddParticipantDialog({
      classInfo: { id: o.class_id, name: o.class_name, one_off: o.one_off },
      session_date: o.session_date,
      excludedIds: new Set(openParticipants.map((x) => x.member_id)),
      after: async (m) => {
        await calendar.refresh();
        openSession = calendar.session(`${o.class_id}|${o.session_date}`) ?? o;
        await showParticipants();
        if (m) showMessage(message, m, 'success');
      },
    });
    return;
  }

  if (button.dataset.action === 'remove') {
    const x = openParticipants.find((y) => y.booking_id === button.dataset.booking);
    if (!x) return;
    const question = x.booking_type === 'weekly'
      ? `${x.full_name} has a weekly booking. Removing them will affect all future weeks. Continue?`
      : `${x.full_name} ${formatDateLong(o.session_date)} class booking be removed?`;
    if (!confirm(question)) return;
    const undo = setButtonBusy(button, '…');
    const { error } = await rpc('cancel_booking', { p_booking_id: x.booking_id });
    undo();
    if (error) return showMessage(message, error);
    await calendar.refresh();
    openSession = calendar.session(`${o.class_id}|${o.session_date}`) ?? o;
    await showParticipants();
    showMessage(message, `${x.full_name} was removed from the class.`, 'success');
  }
}

async function load() {
  const [d, h] = await Promise.all([
    supabase
      .from('classes')
      .select('id, name, instructor_id, weekday, class_date, start_time, end_time, capacity, details, active, instructor:profiles!classes_instructor_id_fkey (full_name)')
      .order('class_date', { ascending: true, nullsFirst: true }).order('weekday').order('start_time'),
    supabase
      .from('profiles')
      .select('id, full_name, role')
      .eq('role', 'instructor')
      .eq('active', true)
      .order('full_name'),
  ]);
  if (d.error || h.error) {
    showPageNotice('Classes could not be loaded. Refresh and try again.', 'error');
    return;
  }
  classes = d.data;
  instructors = h.data;
  render();
  if (calendar) await calendar.refresh();
}

function render() {
  const visible = classes.filter((d) => showInactive.checked || d.active);
  if (visible.length === 0) {
    list.innerHTML = '<li class="empty-list">No classes yet. Use + New class to add one.</li>';
    return;
  }
  list.innerHTML = visible.map((d) => {
    const passed = d.class_date && d.class_date < today();
    const timeText = d.class_date
      ? `${escapeHtml(formatDateLong(d.class_date))} · ${formatTime(d.start_time)} – ${formatTime(d.end_time)}`
      : `Every ${WEEKDAYS[d.weekday]} · ${formatTime(d.start_time)} – ${formatTime(d.end_time)}`;
    const labels = [
      d.class_date ? '<span class="label">One-time</span>' : '<span class="label">Every week</span>',
      passed ? '<span class="label label--inactive">Date passed</span>' : '',
      d.active ? '' : '<span class="label label--inactive">Inactive</span>',
    ].join('');
    return `
    <li class="list-item ${d.active && !passed ? '' : 'list-item--inactive'}">
      <div class="list-item__top">
        <div>
          <div class="class-time">${timeText}</div>
          <div class="list-item__name">${escapeHtml(d.name)}</div>
          <div class="list-item__sub">Instructor: ${escapeHtml(d.instructor?.full_name ?? '')}${d.instructor_id === me.id ? ' (you)' : ''}</div>
          <div class="occupancy">${d.capacity > 0 ? `Capacity: ${d.capacity} people` : '🔒 Closed to member booking (instructor or administrator can add)'}</div>
          ${d.details ? `<div class="list-item__sub" style="white-space:pre-wrap">📋 ${escapeHtml(d.details.length > 140 ? `${d.details.slice(0, 140)}…` : d.details)}</div>` : ''}
        </div>
        <div class="labels">${labels}</div>
      </div>
      <div class="button-group">
        ${d.active
          ? `<button type="button" class="button button--small" data-action="edit" data-id="${d.id}">Edit</button>
             <button type="button" class="button button--secondary button--small" data-action="delete" data-id="${d.id}">Delete</button>`
          : `<button type="button" class="button button--secondary button--small" data-action="reactivate" data-id="${d.id}">Reactivate</button>`}
      </div>
    </li>`;
  }).join('');
}

function updateRepeatFields() {
  const oneOff = form.repeat.value === 'single';
  document.getElementById('day-field').hidden = oneOff;
  document.getElementById('date-field').hidden = !oneOff;
  document.getElementById('new-participant-hint').textContent = oneOff
    ? 'Selected members will be added to this date.'
    : 'Selected members will be added to the weekly class starting on its next date.';
}

async function loadParticipants() {
  const ul = document.getElementById('current-participants');
  const { data, error } = await supabase
    .from('bookings')
    .select('id, booking_type, session_date, member_id, member:profiles!bookings_member_id_fkey (full_name, username)')
    .eq('class_id', editing.id)
    .eq('status', 'approved')
    .or(`booking_type.eq.weekly,session_date.gte.${today()}`)
    .order('booking_type')
    .order('session_date');
  if (error) {
    ul.innerHTML = '<li class="muted">Participants could not be loaded.</li>';
    return;
  }
  currentParticipants = data;
  ul.innerHTML = data.length === 0
    ? '<li class="muted">No participants yet.</li>'
    : data.map((k) => `
      <li>
        <span>${escapeHtml(k.member?.full_name ?? '')}
          <span class="muted">· ${k.booking_type === 'weekly' ? 'every week' : escapeHtml(formatDateShort(k.session_date))}</span></span>
        <button type="button" class="button button--secondary button--small" data-booking="${k.id}">Remove</button>
      </li>`).join('');
}

function addParticipant() {
  if (!editing) return;
  const oneOff = !!editing.class_date;
  openAddParticipantDialog({
    classInfo: { id: editing.id, name: editing.name, one_off: oneOff },
    session_date: oneOff ? editing.class_date : null,
    excludedIds: new Set(currentParticipants.filter((k) => oneOff || k.booking_type === 'weekly').map((k) => k.member_id)),
    after: async (message) => {
      await loadParticipants();
      if (message) showMessage(document.getElementById('participant-message'), message, 'success');
    },
  });
}

async function removeParticipant(event) {
  const button = event.target.closest('button[data-booking]');
  if (!button) return;
  const k = currentParticipants.find((x) => x.id === button.dataset.booking);
  if (!k) return;
  const question = k.booking_type === 'weekly'
    ? `${k.member?.full_name} be removed from every week of this class?`
    : `${k.member?.full_name} ${formatDateLong(k.session_date)} class booking be removed?`;
  if (!confirm(question)) return;
  const undo = setButtonBusy(button, '…');
  const { error } = await rpc('cancel_booking', { p_booking_id: k.id });
  undo();
  const message = document.getElementById('participant-message');
  if (error) return showMessage(message, error);
  showMessage(message, `${k.member?.full_name} was removed from the class.`, 'success');
  await loadParticipants();
}

async function openDialog(classInfo) {
  editing = classInfo;
  hideMessage(formMessage);
  form.reset();
  document.getElementById('class-dialog-title').textContent = classInfo ? 'Edit class' : 'New class';

  const options = [...instructors];
  if (classInfo && !options.some((h) => h.id === classInfo.instructor_id)) {
    options.push({ id: classInfo.instructor_id, full_name: `${classInfo.instructor?.full_name ?? '?'} (no longer an instructor)` });
  }
  form.instructor_id.innerHTML = '<option value="">Select…</option>' +
    options.map((h) => `<option value="${h.id}">${escapeHtml(h.full_name)}</option>`).join('');

  const names = classTypes.filter((type) => type.active).map((type) => type.name);
  const legacyName = classInfo && !names.includes(classInfo.name) ? classInfo.name : null;
  form.elements.namedItem('name').innerHTML = '<option value="">Select…</option>' +
    (legacyName ? `<option value="${escapeHtml(legacyName)}">${escapeHtml(legacyName)} (legacy name)</option>` : '') +
    names.map((a) => `<option value="${escapeHtml(a)}">${escapeHtml(a)}</option>`).join('');

  form.date.min = today();
  if (classInfo) {
    form.elements.namedItem('name').value = classInfo.name;
    form.instructor_id.value = classInfo.instructor_id;
    form.repeat.value = classInfo.class_date ? 'single' : 'weekly';
    form.date.value = classInfo.class_date ?? '';
    form.weekday.value = String(classInfo.weekday);
    form.start_time.value = formatTime(classInfo.start_time);
    form.end_time.value = formatTime(classInfo.end_time);
    form.capacity.value = String(classInfo.capacity);
    form.details.value = classInfo.details ?? '';
  } else {
    if (me.role === 'instructor') form.instructor_id.value = me.id;
    form.start_time.value = '18:00';
    form.end_time.value = '19:30';
    form.capacity.value = '4';
    form.repeat.value = 'weekly';
  }
  updateRepeatFields();

  document.getElementById('new-participant-field').hidden = !!classInfo;
  document.getElementById('current-participant-field').hidden = !classInfo || !classInfo.active;
  hideMessage(document.getElementById('participant-message'));
  if (classInfo) {
    document.getElementById('participant-hint').textContent = classInfo.class_date
      ? 'Adding and removing members takes effect immediately.'
      : 'Members added here are booked every week. For one date, use the instructor’s My classes page. Adding and removing members takes effect immediately.';
    document.getElementById('current-participants').innerHTML = '<li class="muted">Loading…</li>';
    loadParticipants();
  } else {
    newPicker = memberPicker(document.getElementById('new-participant-picker'), await getActiveMembers());
  }

  dialog.showModal();
}

async function save(event) {
  event.preventDefault();
  hideMessage(formMessage);

  const oneOff = form.repeat.value === 'single';
  const data = {
    name: form.elements.namedItem('name').value.trim(),
    instructor_id: form.instructor_id.value,
    class_date: oneOff ? form.date.value : null,
    start_time: form.start_time.value,
    end_time: form.end_time.value,
    capacity: Number(form.capacity.value),
    details: form.details.value.trim() || null,
  };
  if (!oneOff) data.weekday = Number(form.weekday.value);
  if (!data.name) return showMessage(formMessage, 'Select a class.');
  if (!data.instructor_id) return showMessage(formMessage, 'Select an instructor.');
  if (oneOff && !data.class_date) return showMessage(formMessage, 'Choose a date for the one-time class.');
  if (oneOff && data.class_date < today() && data.class_date !== editing?.class_date) {
    return showMessage(formMessage, 'Date cannot be in the past.');
  }
  if (!data.start_time || !data.end_time) return showMessage(formMessage, 'Enter start and end times.');
  if (data.end_time <= data.start_time) return showMessage(formMessage, 'End time must be after start time.');
  if (form.capacity.value === '' || !Number.isInteger(data.capacity) || data.capacity < 0 || data.capacity > 50) {
    return showMessage(formMessage, 'Capacity must be a whole number from 0 to 50 (0 closes member booking).');
  }
  if (editing && data.name === editing.name) delete data.name;
  if (editing && data.instructor_id === editing.instructor_id) delete data.instructor_id;
  if (editing) {
    const becameOneOff = !editing.class_date && oneOff;
    const dateChanged = editing.class_date && oneOff && editing.class_date !== data.class_date;
    const weekdayChanged = !oneOff && editing.weekday !== data.weekday;
    let warning = '';
    if (becameOneOff) warning = 'Changing this weekly class to one-time will cancel its weekly bookings and bookings outside the new date.';
    else if (dateChanged) warning = 'Changing the class date will cancel bookings for the old date.';
    else if (weekdayChanged) warning = 'Changing the class day will cancel future date-only bookings; weekly bookings move to the new day.';
    if (warning && !confirm(`${warning} Continue?`)) return;
    if (data.class_date === editing.class_date) delete data.class_date;
  }

  const selectedMembers = !editing && newPicker ? newPicker.selectedItems() : [];
  if (data.capacity > 0 && selectedMembers.length > data.capacity) {
    return showMessage(formMessage, `Capacity ${data.capacity} people; you can select at most ${data.capacity} members.`);
  }

  const undo = setButtonBusy(document.getElementById('class-save'), 'Saving…');
  const { data: booking, error } = editing
    ? await supabase.from('classes').update(data).eq('id', editing.id).select('id').single()
    : await supabase.from('classes').insert(data).select('id').single();
  if (error) {
    undo();
    return showMessage(formMessage, error.code === 'P0001' ? error.message : 'Class could not be saved. Check the details and try again.');
  }

  let extraMessage = '';
  if (selectedMembers.length) {
    const { added, errors } = await addMembersToClass(
      booking.id, selectedMembers, oneOff ? 'single' : 'weekly', oneOff ? data.class_date : null);
    extraMessage = ` ${added} members added.${errors.length ? ` Could not add: ${errors.join(' ')}` : ''}`;
  }
  undo();

  dialog.close();
  showPageNotice(`${editing ? 'Class updated.' : 'Class added.'}${extraMessage}`, extraMessage.includes('Could not add') ? 'warning' : 'success');
  await load();
}

async function handleListAction(event) {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const classInfo = classes.find((d) => d.id === button.dataset.id);
  if (!classInfo) return;
  hideMessage(pageMessage);

  if (button.dataset.action === 'edit') return openDialog(classInfo);

  if (button.dataset.action === 'delete') {
    if (!confirm(`“${classInfo.name}” be removed? A class with booking or check-in history will be deactivated and open bookings cancelled.`)) return;
    const undo = setButtonBusy(button, 'Deleting…');
    const result = await rpc('delete_class', { p_class_id: classInfo.id });
    undo();
    if (result.error) return showPageNotice(result.error, 'error');
    showPageNotice(result.data === 'inactive'
      ? 'The class has past bookings, so it was deactivated instead of deleted.'
      : 'Class deleted.');
  }

  if (button.dataset.action === 'reactivate') {
    const undo = setButtonBusy(button, 'Saving…');
    const { error } = await supabase.from('classes').update({ active: true }).eq('id', classInfo.id);
    undo();
    if (error) return showPageNotice(error.code === 'P0001' ? error.message : 'Class could not be activated.', 'error');
    showPageNotice('Class reactivated. Old bookings are not restored; members must request again.');
  }
  await load();
}


function renderDetails() {
  const o = openSession;
  const body = document.getElementById('at-details-text');
  body.textContent = o.details || 'No class details yet.';
  body.classList.toggle('muted', !o.details);
  const input = document.getElementById('at-details-input');
  input.value = o.custom_details ? (o.details ?? '') : '';
  input.placeholder = o.custom_details ? '' : (o.details ? `Default: ${o.details}` : 'Write details for this date…');
}

async function loadInstructorNote() {
  const o = openSession;
  const input = document.getElementById('at-note-input');
  const info = document.getElementById('at-note-info');
  input.value = '';
  info.textContent = 'Loading…';
  const { data } = await supabase
    .from('session_notes')
    .select('note, updated_at, author:profiles!session_notes_written_by_fkey (full_name)')
    .eq('class_id', o.class_id)
    .eq('session_date', o.session_date)
    .maybeSingle();
  input.value = data?.note ?? '';
  info.textContent = data
    ? `Last edited by: ${data.author?.full_name ?? '—'} · ${formatDateTime(data.updated_at)}`
    : 'No note yet. Save an empty field to delete it.';
}

// ---------- COMPLETED CLASSES ----------
async function loadCompleted() {
  const start = document.getElementById('comp-start').value;
  const end = document.getElementById('comp-end').value;
  const list = document.getElementById('comp-list');
  if (!start || !end || end < start) {
    return showPageNotice('Choose valid start and end dates.', 'error');
  }
  list.innerHTML = '<li class="empty-list"><span class="spinner" aria-hidden="true"></span> Loading…</li>';
  const { data, error } = await rpc('completed_classes', { p_start_date: start, p_end_date: end });
  if (error) {
    list.innerHTML = '';
    return showPageNotice(error, 'error');
  }
  completedLoaded = true;
  completedItems = data;
  const withNote = data.filter((term) => term.note).length;
  document.getElementById('comp-counter').textContent =
    `${formatDateShort(start)} – ${formatDateShort(end)} · ${data.length} classes · ${withNote} with an instructor note`;
  list.innerHTML = data.length === 0
    ? '<li class="empty-list">No classes ended in this date range.</li>'
    : data.map((term, i) => `
      <li class="list-item" data-order="${i}">
        <div class="list-item__top">
          <div>
            <div class="class-time">${escapeHtml(formatDateLong(term.session_date))} · ${formatTime(term.start_time)} – ${formatTime(term.end_time)}</div>
            <div class="list-item__name">${classEmoji(term.class_name)} ${escapeHtml(term.class_name)}</div>
            <div class="list-item__sub">🧑‍🏫 ${escapeHtml(term.instructor_name)} · 👥 ${term.attended_count} attended / ${term.booked_count} booked</div>
          </div>
          <div class="labels">${term.note ? '<span class="label label--sand">🔒 Has note</span>' : ''}</div>
        </div>
        <div class="button-group">
          <button type="button" class="button button--secondary button--small" data-action="open-note" aria-expanded="false">
            ${term.note ? '🔒 View instructor note' : '🔒 Add instructor note'}</button>
        </div>
        <div class="comp-note" hidden>
          ${term.details ? `<p class="details-text">📋 ${escapeHtml(term.details)}</p>` : ''}
          <label class="hidden" for="comp-note-${i}">Instructor note</label>
          <textarea id="comp-note-${i}" maxlength="4000" placeholder="How did the class go?">${escapeHtml(term.note ?? '')}</textarea>
          <div class="hint">${term.note ? `Last edited by: ${escapeHtml(term.note_author ?? '—')} · ${escapeHtml(formatDateTime(term.note_updated_at))}` : 'No note yet.'}</div>
          <button type="button" class="button button--small" data-action="save-note">Save note</button>
        </div>
      </li>`).join('');
}

async function completedAction(event) {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const li = button.closest('[data-order]');
  const term = completedItems[Number(li.dataset.sort)];
  if (!term) return;

  if (button.dataset.action === 'open-note') {
    const field = li.querySelector('.comp-note');
    field.hidden = !field.hidden;
    button.setAttribute('aria-expanded', String(!field.hidden));
    return;
  }
  if (button.dataset.action === 'save-note') {
    const undo = setButtonBusy(button, 'Saving…');
    const { error } = await rpc('save_instructor_note', {
      p_class_id: term.class_id, p_session_date: term.session_date, p_note: li.querySelector('textarea').value,
    });
    undo();
    if (error) return showPageNotice(error, 'error');
    showPageNotice('🔒 Instructor note saved.');
    await loadCompleted();
  }
}
