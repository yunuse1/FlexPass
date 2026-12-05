import { guardPage, PAGES, ROLE_LABELS } from '../auth.js';
import { escapeHtml, renderTopMenu } from '../ui.js';
import { today, classEmoji, addDays, isoWeekday, rpc, formatTime, formatDateLong } from '../class-helpers.js';

const WEEKDAYS_SHORT = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

const profile = await guardPage();
if (profile) init();

async function init() {
  renderTopMenu(profile);
  document.getElementById('welcome-name').textContent = (profile.full_name || profile.username).split(' ')[0];
  if (profile.role !== 'member') {
    document.getElementById('role-text').textContent = `Your role: ${ROLE_LABELS[profile.role]}`;
  }

  const S = PAGES;
  const link = (address, body, secondary = false) =>
    `<a class="button ${secondary ? 'button--secondary' : ''}" href="${address}">${body}</a>`;

  if (profile.role === 'member') {
    document.getElementById('class-shortcuts').innerHTML =
      link(S.classes, 'Browse classes') + link(S.myBookingStatus, 'My bookings', true) + link(S.myMembership, 'My Membership', true);
  } else {
    if (profile.role === 'instructor') {
      document.getElementById('class-title').textContent = 'Your next class';
      document.getElementById('class-shortcuts').innerHTML = link(S.myClasses, 'My classes');
    } else {
      document.getElementById('class-title').closest('.card').hidden = true;
    }
    const management = [link(S.approvals, 'Approvals'), link(S.classManagement, 'Class management', true)];
    if (profile.role === 'admin') {
      management.unshift(link(S.dashboard, 'Dashboard'));
      management.push(
        link(S.attendance, 'Check-in', true),
        link(S.adminMembers, 'Members', true),
        link(S.plans, 'Plans', true),
        link(S.adminRequests, 'Password requests', true),
        link(S.settings, 'Settings', true),
      );
    } else {
      management.push(link(S.adminMembers, 'Members', true));
    }
    document.getElementById('management-buttons').innerHTML = management.join('');
    document.getElementById('management-shortcuts').hidden = false;
  }

  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
  if (profile.role !== 'admin') loadClasses();
  if (profile.role === 'member') attendanceCard();
}

async function attendanceCard() {
  document.getElementById('attendance-card').hidden = false;
  const { data } = await rpc('my_penalty_total');
  const container = document.getElementById('penalty-summary');
  if (typeof data === 'number') {
    container.innerHTML = data > 0
      ? `🟥 Your penalty points: <b>${data}</b> · <a href="/my-penalty-points.html">details</a>`
      : '🟢 No penalty points. Keep it up!';
    container.hidden = false;
  }
}

async function loadClasses() {
  const container = document.getElementById('upcoming-class');
  const { data, error } = await rpc('session_list', { p_start_date: today(), p_end_date: addDays(today(), 13) });
  if (error) {
    container.innerHTML = `<p class="muted">${escapeHtml(error)}</p>`;
    return;
  }
  if (profile.role === 'member') tenDayStrip(data);
  nextClass(data);
}

function tenDayStrip(data) {
  const b = today();
  const mine = data.filter((o) =>
    (o.booking_status === 'approved' && !o.cannot_attend) || o.booking_status === 'pending');
  const days = Array.from({ length: 10 }, (_, i) => addDays(b, i));
  document.getElementById('ten-day').innerHTML = days.map((g) => {
    const d = new Date(`${g}T00:00:00Z`);
    const list = mine.filter((o) => o.session_date === g);
    return `
      <div class="ten-day__day ${g === b ? 'today' : ''}">
        <div class="ten-day__start"><b>${d.getUTCDate()}</b><small>${g === b ? 'Today' : WEEKDAYS_SHORT[isoWeekday(g)]}</small></div>
        ${list.length
          ? list.map((o) => `
            <a class="mini-class ${o.booking_status === 'pending' ? 'pending' : ''}" href="/classes.html?date=${g}">
              <b>${formatTime(o.start_time)} ${classEmoji(o.class_name)}</b>${escapeHtml(o.class_name)}${o.booking_status === 'pending' ? ' · ⏳' : ''}
            </a>`).join('')
          : `<a class="ten-day__empty touch" href="/classes.html?date=${g}">No class · choose one</a>`}
      </div>`;
  }).join('');
  document.getElementById('ten-day-section').hidden = false;
}

function nextClass(data) {
  const container = document.getElementById('upcoming-class');
  const now = Date.now();
  const next = data.find((o) => new Date(o.starts_at).getTime() > now && (
    profile.role === 'member'
      ? o.booking_status === 'approved' && !o.cannot_attend
      : o.instructor_id === profile.id));

  if (!next) {
    container.innerHTML = `<p class="muted">${profile.role === 'member'
      ? 'You have no approved classes in the next two weeks.'
      : 'You have no classes in the next two weeks.'}</p>`;
    return;
  }
  container.innerHTML = `
    <div class="class-time">${escapeHtml(formatDateLong(next.session_date))} · ${formatTime(next.start_time)} – ${formatTime(next.end_time)}</div>
    <div class="list-item__name">${classEmoji(next.class_name)} ${escapeHtml(next.class_name)}</div>
    <p class="list-item__sub">${profile.role === 'member'
      ? `Instructor: ${escapeHtml(next.instructor_name)}`
      : `${next.occupancy}${next.capacity ? `/${next.capacity}` : ''} people`}</p>`;
}
