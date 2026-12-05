import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showPageNotice, renderTopMenu } from '../ui.js';
import { today, WEEKDAYS, addDays, isoWeekday, rpc, formatTime, formatDateLong } from '../class-helpers.js';

const me = await guardPage({ admin: true });

let classes = [];
let members = [];
let bookedMembers = [];
let attendanceRecords = [];

const classSelect = document.getElementById('class-select');
const dateSelect = document.getElementById('date-pick');
const bookedList = document.getElementById('booked-list');
const extraList = document.getElementById('extra-list');
const extraMember = document.getElementById('extra-member');
const pageMessage = document.getElementById('page-message');

if (me) init();

async function init() {
  renderTopMenu(me);
  const [d, u] = await Promise.all([
    supabase.from('classes').select('id, name, weekday, class_date, start_time, end_time').eq('active', true)
      .order('class_date', { ascending: true, nullsFirst: true }).order('weekday').order('start_time'),
    supabase.from('profiles').select('id, full_name, username').eq('role', 'member').eq('active', true).order('full_name'),
  ]);
  classes = d.data ?? [];
  members = u.data ?? [];

  if (classes.length === 0) {
    showPageNotice('No active classes. Add one in Class management.', 'info');
  } else {
    classSelect.innerHTML = classes.map((x) =>
      `<option value="${x.id}">${escapeHtml(x.name)} · ${x.class_date ? escapeHtml(formatDateLong(x.class_date)) : `Every ${WEEKDAYS[x.weekday]}`} ${formatTime(x.start_time)}</option>`).join('');
    classSelect.addEventListener('change', populateDates);
    dateSelect.addEventListener('change', load);
    bookedList.addEventListener('click', mark);
    extraList.addEventListener('click', mark);
    document.getElementById('extra-add').addEventListener('click', addExtra);
    populateDates();
  }
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

const selectedClass = () => classes.find((x) => x.id === classSelect.value);

function populateDates() {
  const classInfo = selectedClass();
  const todayDate = today();
  const dates = [];
  if (classInfo.class_date) {
    dates.push(classInfo.class_date);
  } else {
    const last = addDays(todayDate, -((isoWeekday(todayDate) - classInfo.weekday + 7) % 7));
    for (let i = 0; i < 9; i++) dates.push(addDays(last, -7 * i));
  }
  dateSelect.innerHTML = dates.map((term) =>
    `<option value="${term}">${escapeHtml(formatDateLong(term))}${term === todayDate ? ' (today)' : ''}</option>`).join('');
  load();
}

async function load() {
  hideMessage(pageMessage);
  const classInfo = selectedClass();
  const session_date = dateSelect.value;
  const [k, y] = await Promise.all([
    rpc('session_participants', { p_class_id: classInfo.id, p_session_date: session_date }),
    supabase.from('attendance').select('id, member_id, source').eq('class_id', classInfo.id).eq('session_date', session_date),
  ]);
  if (k.error || y.error) return showPageNotice(k.error ?? 'Check-ins could not be loaded.', 'error');
  bookedMembers = k.data;
  attendanceRecords = y.data;
  render();
  document.getElementById('attendance-field').hidden = false;
}

function row(member, attended, noteText = '') {
  return `
    <li class="list-item">
      <div class="list-item__top">
        <div>
          <div class="list-item__name">${escapeHtml(member.full_name)}</div>
          <div class="list-item__sub">@${escapeHtml(member.username)}${noteText ? ` · ${noteText}` : ''}</div>
        </div>
        <button type="button" class="button button--small ${attended ? 'button--success' : 'button--secondary'}"
                data-member="${member.member_id ?? member.id}" data-attended="${attended ? '1' : '0'}" aria-pressed="${attended}">
          ${attended ? '✓ Attended' : 'No-show'}
        </button>
      </div>
    </li>`;
}

function render() {
  const attendees = new Set(attendanceRecords.map((y) => y.member_id));
  bookedList.innerHTML = bookedMembers.length
    ? bookedMembers.map((k) => row(k, attendees.has(k.member_id), k.cannot_attend ? 'reported an absence' : '')).join('')
    : '<li class="empty-list">No approved members for this session.</li>';

  const bookedIds = new Set(bookedMembers.map((k) => k.member_id));
  const extra = attendanceRecords.filter((y) => !bookedIds.has(y.member_id));
  extraList.innerHTML = extra.length
    ? extra.map((y) => {
      const u = members.find((x) => x.id === y.member_id) ?? { id: y.member_id, full_name: '(inactive member)', username: '' };
      return row(u, true);
    }).join('')
    : '<li class="empty-list">No unbooked attendees.</li>';

  const availableMembers = members.filter((u) => !bookedIds.has(u.id) && !attendees.has(u.id));
  extraMember.innerHTML = availableMembers.length
    ? availableMembers.map((u) => `<option value="${u.id}">${escapeHtml(u.full_name)} (@${escapeHtml(u.username)})</option>`).join('')
    : '<option value="">No members to add</option>';
}

async function mark(event) {
  const button = event.target.closest('button[data-member]');
  if (!button) return;
  const memberId = button.dataset.member;
  const attended = button.dataset.attended === '1';
  const classInfo = selectedClass();
  const undo = setButtonBusy(button, '…');
  const { error } = attended
    ? await supabase.from('attendance').delete().eq('class_id', classInfo.id).eq('session_date', dateSelect.value).eq('member_id', memberId)
    : await supabase.from('attendance').insert({ class_id: classInfo.id, session_date: dateSelect.value, member_id: memberId });
  undo();
  if (error) return showPageNotice(error.code === 'P0001' ? error.message : 'Check-in could not be saved.', 'error');
  await load();
}

async function addExtra() {
  if (!extraMember.value) return;
  const button = document.getElementById('extra-add');
  const undo = setButtonBusy(button, 'Adding…');
  const { error } = await supabase.from('attendance').insert({ class_id: selectedClass().id, session_date: dateSelect.value, member_id: extraMember.value });
  undo();
  if (error) return showPageNotice(error.code === 'P0001' ? error.message : 'Check-in could not be saved.', 'error');
  await load();
}
