import { supabase } from './supabase.js';

export const WEEKDAYS = ['', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

export const CLASS_EMOJI = { 'Pilates Mat': '🧘', Reformer: '💪', Yoga: '🧘', HIIT: '⚡', Dance: '💃', 'Open Gym': '🏋️', 'Club Meeting': '◆' };
export const classEmoji = (name) => CLASS_EMOJI[name] ?? '◆';
export async function loadClassTypes() {
  const { data } = await supabase.from('class_types').select('name, emoji');
  for (const type of data ?? []) CLASS_EMOJI[type.name] = type.emoji;
}
const TIME_ZONE = 'Europe/Istanbul';

export function today() {
  return new Intl.DateTimeFormat('en-CA', { timeZone: TIME_ZONE }).format(new Date());
}

export function addDays(session_date, weekday) {
  const d = new Date(`${session_date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + weekday);
  return d.toISOString().slice(0, 10);
}

export function isoWeekday(session_date) {
  const dayOfWeek = new Date(`${session_date}T00:00:00Z`).getUTCDay();
  return dayOfWeek === 0 ? 7 : dayOfWeek;
}

export function weekStart(session_date) {
  return addDays(session_date, 1 - isoWeekday(session_date));
}

const longDateFormat = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', day: 'numeric', month: 'long', weekday: 'long' });
const shortDateFormat = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', day: 'numeric', month: 'long' });
const dateTimeFormat = new Intl.DateTimeFormat('en-GB', {
  timeZone: TIME_ZONE, day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit',
});

export function formatDateLong(session_date) {
  return longDateFormat.format(new Date(`${session_date}T00:00:00Z`));
}
export function formatDateShort(session_date) {
  return shortDateFormat.format(new Date(`${session_date}T00:00:00Z`));
}
export function formatDateTime(value) {
  return value ? dateTimeFormat.format(new Date(value)) : '';
}
// '09:30:00' → '09:30'
export function formatTime(time) {
  return String(time ?? '').slice(0, 5);
}

export async function rpc(name, params = {}) {
  try {
    const { data, error } = await supabase.rpc(name, params);
    if (!error) return { data: data };
    if (error.code === 'P0001' && error.message) return { error: error.message };
    if (error.code === '23505') return { error: 'This booking already exists.' };
    console.error(name, error);
    return { error: 'The action could not be completed. Please try again.' };
  } catch {
    return { error: 'Could not reach the server. Check your connection and try again.' };
  }
}

let settingsCache = null;
export async function getSettings() {
  if (settingsCache) return settingsCache;
  const { data } = await supabase.from('settings').select('cancel_days_before, cancel_cutoff_time, whatsapp_link').maybeSingle();
  settingsCache = data ?? { cancel_days_before: 1, cancel_cutoff_time: '20:00:00', whatsapp_link: null };
  return settingsCache;
}

export function whatsappNumber(phone) {
  let n = String(phone ?? '').replace(/\D/g, '');
  if (n.startsWith('00')) n = n.slice(2);
  if (n.startsWith('0')) n = `90${n.slice(1)}`;
  else if (n.length === 10 && n.startsWith('5')) n = `90${n}`;
  return n.length >= 11 ? n : null;
}

export async function instructorWhatsappLink(bookingId, classInfo, memberName) {
  const { data } = await rpc('get_instructor_phone', { p_booking_id: bookingId });
  const number = whatsappNumber(data);
  if (!number) return null;
  const message = classInfo.session_date
    ? `Hello, ${formatDateLong(classInfo.session_date)} ${formatTime(classInfo.start_time)} ${classInfo.name} class. I cannot attend. – ${memberName}`
    : `Hello, ${classInfo.name} class (every ${WEEKDAYS[classInfo.weekday]?.toLocaleLowerCase('en-GB') ?? ''} ${formatTime(classInfo.start_time)}) I can no longer attend. – ${memberName}`;
  return `https://wa.me/${number}?text=${encodeURIComponent(message)}`;
}

export function cancellationRuleText(setting) {
  const time = formatTime(setting.cancel_cutoff_time);
  if (Number(setting.cancel_days_before) === 0) return `at ${time} on the class day`;
  return `at ${time}, ${setting.cancel_days_before} day(s) before class`;
}
