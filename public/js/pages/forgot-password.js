import { invokeFunction } from '../supabase.js';
import { setButtonBusy, hideMessage, showMessage } from '../ui.js';

const form = document.getElementById('request-form');
const message = document.getElementById('message');

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  hideMessage(message);

  const username = form.username.value.trim().toLowerCase();
  if (!username) {
    showMessage(message, 'Enter your username.');
    return;
  }

  const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Sending…');
  const result = await invokeFunction('password-reset-request', { username: username });
  undo();
  if (result.error) {
    showMessage(message, result.error);
    return;
  }
  showMessage(message, result.message, 'success');
  form.hidden = true;
});
