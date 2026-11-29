// The import page: reads the chosen file in the browser, encrypts it with the names to the
// Apple TV's key (hpke.js) and sends it. Nothing leaves the browser unencrypted, and
// nothing is stored. The code comes from the part of the address after "#", which the
// browser never sends, or from the code field.
//
// If the accepted profile asks for something that can usefully be typed here, a second
// step asks for it and sends it the same way: the user name when the profile does not fix
// it, and the passwords only when the profile allows saving them. The answer to a static
// challenge, and a password that may not be saved, are asked on the Apple TV at each
// connect. ImportSession.swift applies the same rule (asksOnImportPage).

import { sealUpload, sealCredentials, openAnswer, base64ToBytes, CODE_PATTERN } from './hpke.js';

const page = document.getElementById('page');
const form = document.getElementById('form');
const fileInput = document.getElementById('file');
const nameInput = document.getElementById('name');
const codeField = document.getElementById('code-field');
const codeInput = document.getElementById('code');
const sendButton = document.getElementById('send');
const message = document.getElementById('message');

const signInForm = document.getElementById('sign-in');
const signInHeading = document.getElementById('sign-in-heading');
const userNameField = document.getElementById('user-name-field');
const userNameInput = document.getElementById('user-name');
const fixedUserNameField = document.getElementById('fixed-user-name-field');
const fixedUserName = document.getElementById('fixed-user-name');
const passwordField = document.getElementById('password-field');
const passwordInput = document.getElementById('password');
const keyPasswordField = document.getElementById('key-password-field');
const keyPasswordInput = document.getElementById('key-password');
const saveField = document.getElementById('save-field');
const saveInput = document.getElementById('save');
const saveNote = document.getElementById('save-note');
const codeNote = document.getElementById('code-note');
const continueButton = document.getElementById('continue');
const laterButton = document.getElementById('later');
const signInMessage = document.getElementById('sign-in-message');

const reasons = {
  'not-text': () => 'This file is not a profile. Choose an .ovpn file.',
  'empty': () => 'This file is not a profile. Choose an .ovpn file.',
  'too-large': () => 'This file is too large to be a profile.',
  'refers-to-files': (answer) => {
    const files = Array.isArray(answer.files) ? answer.files.join(', ') : '';
    return 'This profile refers to separate files' + (files ? ': ' + files : '') +
      '. Choose a profile that contains its certificates and keys.';
  },
  'needs-external-certificate': () => 'This profile has no client certificate and key of its own.',
  'unusable-directives': (answer) => {
    const names = Array.isArray(answer.directives) ? answer.directives : [];
    return 'This profile has ' + (names.length === 1 ? 'a line' : 'lines') +
      ' that this app cannot use' + (names.length ? ': ' + names.join(', ') : '') + '.';
  },
  'certificate-expired': (answer) => {
    const expiry = new Date(answer.expiry);
    const date = isNaN(expiry.getTime()) ? '' :
      ' on ' + expiry.toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' });
    return 'The certificate in this profile expired' + date + '. Ask for a new profile.';
  },
  'unreadable': (answer) =>
    'This profile cannot be read' + (answer.message ? ': ' + answer.message : '.'),
  'wrong-code': () => 'The code is wrong. Check the code on your Apple TV and try again.',
  'code-expired': () =>
    'This code has expired. Reload this page and enter the new code shown on your Apple TV, or scan its new QR code.',
  'already-received': () => 'A profile was already received. Continue on your Apple TV.',
  'too-many-attempts': () => 'Too many wrong codes. Wait a moment and try again.',
  'bad-request': () => 'Sending failed. Reload this page and try again.',
  'invalid-sign-in': () =>
    'These sign-in details are too long or contain characters that cannot be used. Check them and try again.',
};

// Shown without the error colour: nothing went wrong that the user could fix here.
const NOT_TAKEN = 'The Apple TV did not take the sign-in details. ' +
  'If the profile is already added there, enter them on the Apple TV when you connect.';

function say(text, kind) {
  message.textContent = text;
  message.className = kind || '';
}

function reasonText(answer) {
  const describe = reasons[answer.reason || answer.error];
  return describe ? describe(answer) : 'Sending failed. Reload this page and try again.';
}

function supported() {
  return typeof crypto === 'object' && typeof crypto.getRandomValues === 'function' &&
    typeof TextEncoder === 'function' && typeof TextDecoder === 'function' &&
    typeof fetch === 'function' && typeof Blob === 'function' &&
    typeof Blob.prototype.arrayBuffer === 'function' && typeof atob === 'function';
}

function codeFromAddress() {
  const match = /^#([0-9]{6})$/.exec(location.hash);
  return match ? match[1] : null;
}

function stem(fileName) {
  const dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.slice(0, dot) : fileName;
}

let publicKey = null;
let suggestedName = '';
let finished = false;
// The code that opened the profile upload, for the sign-in upload.
let acceptedCode = null;
let signInFinished = false;

function finish(text, kind) {
  finished = true;
  say(text, kind);
  for (const control of form.elements) control.disabled = true;
}

// What the profile asks for, from the accepted answer; nothing when it has no "signIn".
function signInNeeds(answer) {
  const given = answer.signIn && typeof answer.signIn === 'object' ? answer.signIn : {};
  return {
    userName: given.userName === true,
    fixedUserName: typeof given.fixedUserName === 'string' && given.fixedUserName !== '' ? given.fixedUserName : null,
    password: given.password === true,
    keyPassword: given.keyPassword === true,
    staticChallenge: given.staticChallenge === true,
    savingAllowed: given.savingAllowed === true,
  };
}

// The second step appears for a user name the profile does not fix, or for a password of
// either kind that the profile allows saving.
function hasSignInStep(needs) {
  return (needs.userName && !needs.fixedUserName) || (needs.savingAllowed && (needs.password || needs.keyPassword));
}

// "a", "a and b", "a, b and c".
function joinList(items) {
  if (items.length <= 1) return items.join('');
  return items.slice(0, -1).join(', ') + ' and ' + items[items.length - 1];
}

// The sentence after the first step when there is no second one.
function sentWithoutSignIn(needs) {
  const asked = [];
  if (needs.password) asked.push(needs.userName && !needs.fixedUserName ? 'the user name and password' : 'the password');
  if (needs.keyPassword) asked.push('the password of the private key');
  if (needs.staticChallenge) asked.push('the code');
  if (asked.length === 0) return 'Sent. Continue on your Apple TV.';
  return 'Sent. Continue on your Apple TV. It asks for ' + joinList(asked) + ' when you connect.';
}

function signInHeadingText(needs) {
  if (needs.userName && needs.keyPassword) {
    return 'This profile needs a user name and password, and its private key is protected by a password.';
  }
  if (needs.keyPassword) return 'The private key in this profile is protected by a password.';
  return 'This profile needs a user name and password.';
}

function sayInSignIn(text, kind) {
  signInMessage.textContent = text;
  signInMessage.className = kind || '';
}

function finishSignIn(text, kind) {
  signInFinished = true;
  sayInSignIn(text, kind);
  for (const control of signInForm.elements) control.disabled = true;
}

function updatePasswordFields() {
  const save = !saveField.hidden && saveInput.checked;
  passwordInput.disabled = !save;
  keyPasswordInput.disabled = !save;
}

function showSignIn(needs) {
  signInHeading.textContent = signInHeadingText(needs);
  userNameField.hidden = !(needs.userName && !needs.fixedUserName);
  fixedUserNameField.hidden = !(needs.userName && needs.fixedUserName);
  fixedUserName.textContent = needs.fixedUserName || '';
  passwordField.hidden = !(needs.password && needs.savingAllowed);
  keyPasswordField.hidden = !(needs.keyPassword && needs.savingAllowed);
  saveField.hidden = !(needs.savingAllowed && (needs.password || needs.keyPassword));
  saveNote.hidden = !(!needs.savingAllowed && (needs.password || needs.keyPassword));
  codeNote.hidden = !needs.staticChallenge;
  updatePasswordFields();
  say('');
  form.hidden = true;
  signInForm.hidden = false;
  const first = [userNameInput, passwordInput, keyPasswordInput].find((input) => !input.closest('.field').hidden);
  if (first) first.focus();
}

// The values to send: only fields that are shown, passwords only while saving is on, and
// an empty field as absent.
function typedCredentials() {
  const value = (input) =>
    (input.closest('.field').hidden || input.disabled || input.value === '' ? undefined : input.value);
  const values = { userName: value(userNameInput), password: value(passwordInput), keyPassword: value(keyPasswordInput) };
  const any = Object.values(values).some((item) => item !== undefined);
  return any ? values : null;
}

async function sendSignIn(event) {
  event.preventDefault();
  if (signInFinished) return;
  const values = typedCredentials();
  if (!values) {
    finishSignIn('Continue on your Apple TV.', 'success');
    return;
  }
  continueButton.disabled = true;
  laterButton.disabled = true;
  sayInSignIn('Sending…');
  try {
    const upload = sealCredentials(Object.assign({ publicKey, code: acceptedCode }, values));
    let response;
    try {
      response = await fetch('/upload', {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body: upload.body,
        cache: 'no-store',
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
      });
    } catch (error) {
      finishSignIn(NOT_TAKEN);
      return;
    }
    let answer;
    try {
      answer = await response.json();
    } catch (error) {
      sayInSignIn(reasons['bad-request'](), 'error');
      return;
    }
    if (typeof answer.sealed === 'string') answer = openAnswer(upload.answerKey, answer.sealed);
    if (answer.result === 'accepted') {
      finishSignIn('Sent. Continue on your Apple TV.', 'success');
    } else if (['sign-in-not-expected', 'code-expired', 'already-received'].includes(answer.error)) {
      finishSignIn(NOT_TAKEN);
    } else {
      sayInSignIn(reasonText(answer), 'error');
    }
  } catch (error) {
    sayInSignIn(reasons['bad-request'](), 'error');
  } finally {
    if (!signInFinished) {
      continueButton.disabled = false;
      laterButton.disabled = false;
    }
  }
}

fileInput.addEventListener('change', () => {
  const file = fileInput.files[0];
  if (!file) return;
  // A new file brings its name, unless the user typed a name of their own.
  if (nameInput.value === '' || nameInput.value === suggestedName) {
    suggestedName = stem(file.name).slice(0, nameInput.maxLength);
    nameInput.value = suggestedName;
  }
  say('');
});

async function send(event) {
  event.preventDefault();
  if (finished) return;
  const file = fileInput.files[0];
  if (!file) {
    say('Choose a profile file first.', 'error');
    return;
  }
  const code = codeFromAddress() || codeInput.value.replace(/\s+/g, '');
  if (!CODE_PATTERN.test(code)) {
    codeField.hidden = false;
    say('Enter the six-digit code shown on your Apple TV.', 'error');
    codeInput.focus();
    return;
  }
  if (file.size > Number(page.dataset.maxSize)) {
    say(reasons['too-large'](), 'error');
    return;
  }

  sendButton.disabled = true;
  say('Sending…');
  try {
    const fileBytes = new Uint8Array(await file.arrayBuffer());
    const upload = sealUpload({ publicKey, code, fileBytes, fileName: file.name, typedName: nameInput.value });
    let response;
    try {
      response = await fetch('/upload', {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body: upload.body,
        cache: 'no-store',
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
      });
    } catch (error) {
      say('The Apple TV could not be reached. Check that this device is on the same network, then try again. ' +
        'If the Apple TV now shows a different address, open that address instead.', 'error');
      return;
    }
    let answer;
    try {
      answer = await response.json();
    } catch (error) {
      say(reasons['bad-request'](), 'error');
      return;
    }
    if (typeof answer.sealed === 'string') answer = openAnswer(upload.answerKey, answer.sealed);
    if (answer.result === 'accepted') {
      const needs = signInNeeds(answer);
      if (hasSignInStep(needs)) {
        finished = true;
        acceptedCode = code;
        showSignIn(needs);
      } else {
        finish(sentWithoutSignIn(needs), 'success');
      }
    } else if (answer.error === 'code-expired' || answer.error === 'already-received') {
      finish(reasonText(answer), 'error');
    } else {
      if (answer.error === 'wrong-code') codeField.hidden = false;
      say(reasonText(answer), 'error');
    }
  } catch (error) {
    say(reasons['bad-request'](), 'error');
  } finally {
    if (!finished) sendButton.disabled = false;
  }
}

function start() {
  // A new code from a scanned QR code changes only the part after "#", which does not
  // reload the page; the page must load again to get the new key.
  window.addEventListener('hashchange', () => location.reload());
  if (!supported()) {
    page.dataset.state = 'old';
    return;
  }
  const key = page.dataset.key || '';
  if (key === '') {
    page.dataset.state = 'ready';
    finish(reasons['already-received'](), 'error');
    return;
  }
  publicKey = base64ToBytes(key);
  codeField.hidden = codeFromAddress() !== null;
  form.addEventListener('submit', send);
  signInForm.addEventListener('submit', sendSignIn);
  saveInput.addEventListener('change', updatePasswordFields);
  laterButton.addEventListener('click', () => {
    if (!signInFinished) finishSignIn('Continue on your Apple TV.', 'success');
  });
  page.dataset.state = 'ready';
}

start();
