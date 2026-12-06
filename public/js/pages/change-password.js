import { invokeFunction } from '../supabase.js';
import { PAGES, takeReturnUrl, guardPage } from '../auth.js';
import { setButtonBusy, hideMessage, showMessage, initPasswordToggles, renderTopMenu } from '../ui.js';

const MIN_LENGTH = 8;

const profile = await guardPage({ passwordPage: true });
if (profile) init(profile);

function init(profile) {
  const required = profile.must_change_password;
  renderTopMenu(profile, { logoutOnly: required });

  document.getElementById('required-info').hidden = !required;
  document.getElementById('current-field').hidden = required;
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
  initPasswordToggles();

  const form = document.getElementById('password-form');
  const message = document.getElementById('message');

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    hideMessage(message);

    const current = form.current_password.value;
    const newValue = form.new_password.value;
    const repeat = form.new_password_repeat.value;

    if (!required && !current) return showMessage(message, 'Enter your current password.');
    if (newValue.length < MIN_LENGTH) return showMessage(message, `New password must be at least ${MIN_LENGTH} characters.`);
    if (newValue !== repeat) return showMessage(message, 'New passwords do not match.');
    if (!required && newValue === current) return showMessage(message, 'New password must differ from your current password.');

    const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Saving…');
    const body = { new_password: newValue };
    if (!required) body.current_password = current;
    const result = await invokeFunction('change-password', body);
    undo();

    if (result.error) return showMessage(message, result.error);

    form.reset();
    if (required) {
      window.location.replace(takeReturnUrl() ?? PAGES.home);
    } else {
      showMessage(message, 'Your password was changed.', 'success');
    }
  });
}
