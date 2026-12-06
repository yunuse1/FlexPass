import { BRAND, loadFacility } from '../brand.js';
import { takeReturnUrl, login, redirectIfSignedIn, PAGES } from '../auth.js';
import { setButtonBusy, hideMessage, showMessage, initPasswordToggles } from '../ui.js';

redirectIfSignedIn();
initPasswordToggles();

loadFacility().then(({ name }) => {
  document.querySelector('.welcome h1').textContent = name;
  document.querySelector('.welcome .logo').textContent = BRAND.logo;
  document.querySelector('.welcome p').textContent = BRAND.tagline;
});

const form = document.getElementById('login-form');
const message = document.getElementById('message');

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  hideMessage(message);

  const username = form.username.value.trim().toLowerCase();
  const password = form.password.value;
  if (!username || !password) {
    showMessage(message, 'Enter your username and password.');
    return;
  }

  const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Signing in…');
  const result = await login(username, password);
  if (result.error) {
    undo();
    showMessage(message, result.error);
    form.password.value = '';
    form.password.focus();
    return;
  }
  window.location.replace(result.must_change_password ? PAGES.changePassword : (takeReturnUrl() ?? PAGES.home));
});
