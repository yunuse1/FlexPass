import { showPageNotice, hideMessage } from './ui.js';

const MAX_RANGE = 62;

export function dateRangePanel({ defaultStart, defaultEnd, selected, reset }) {
  const dashboard = document.getElementById('date-dashboard');
  const button = document.getElementById('date-pick-button');
  const start = document.getElementById('range-start');
  const end = document.getElementById('range-end');
  const spin = document.getElementById('reset-default');
  start.value = defaultStart;
  end.value = defaultEnd;

  button.addEventListener('click', () => {
    dashboard.hidden = !dashboard.hidden;
    button.setAttribute('aria-expanded', String(!dashboard.hidden));
  });

  dashboard.addEventListener('submit', (event) => {
    event.preventDefault();
    const message = document.getElementById('page-message');
    if (message) hideMessage(message);
    if (!start.value || !end.value) return showPageNotice('Choose start and end dates.', 'error');
    if (end.value < start.value) return showPageNotice('End date cannot be before start date.', 'error');
    const diff = (new Date(end.value) - new Date(start.value)) / 86400000;
    if (diff > MAX_RANGE) return showPageNotice('You can select a range of up to two months.', 'error');
    spin.hidden = false;
    selected({ start: start.value, end: end.value });
  });

  spin.addEventListener('click', () => {
    spin.hidden = true;
    dashboard.hidden = true;
    button.setAttribute('aria-expanded', 'false');
    reset();
  });
}
