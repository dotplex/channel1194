// The sender side of HPKE (RFC 9180) in base mode, for the one suite the upload uses:
// DHKEM(X25519, HKDF-SHA256), HKDF-SHA256 and ChaCha20-Poly1305. Section numbers refer to
// the RFC. Below it, the upload's own format: the message, its envelope and the answer.
//
// The only source of randomness is crypto.getRandomValues; crypto.subtle is not used,
// because a page from a private address in the local network does not get it.

import { x25519 } from '@noble/curves/ed25519.js';
import { extract, expand } from '@noble/hashes/hkdf.js';
import { sha256 } from '@noble/hashes/sha2.js';
import { chacha20poly1305 } from '@noble/ciphers/chacha.js';

const encoder = new TextEncoder();
const utf8 = (text) => encoder.encode(text);
const EMPTY = new Uint8Array(0);

export function concat(...parts) {
  let length = 0;
  for (const part of parts) length += part.length;
  const out = new Uint8Array(length);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

// Section 3: I2OSP, big-endian, for values up to 2^53.
function i2osp(value, length) {
  if (!Number.isSafeInteger(value) || value < 0) throw new Error('i2osp: invalid value');
  const out = new Uint8Array(length);
  for (let i = length - 1; i >= 0 && value > 0; i--) {
    out[i] = value % 256;
    value = Math.floor(value / 256);
  }
  if (value > 0) throw new Error('i2osp: value too large');
  return out;
}

// Section 7: the identifiers and sizes of this suite.
const KEM_ID = 0x0020;  // DHKEM(X25519, HKDF-SHA256)
const KDF_ID = 0x0001;  // HKDF-SHA256
const AEAD_ID = 0x0003; // ChaCha20Poly1305
const N_SECRET = 32;
const N_PK = 32;
const N_SK = 32;
const N_K = 32;
const N_N = 12;
const N_H = 32;
const MODE_BASE = 0x00;

const VERSION_LABEL = utf8('HPKE-v1');
const KEM_SUITE_ID = concat(utf8('KEM'), i2osp(KEM_ID, 2));
const HPKE_SUITE_ID = concat(utf8('HPKE'), i2osp(KEM_ID, 2), i2osp(KDF_ID, 2), i2osp(AEAD_ID, 2));

// Section 4: labelled HKDF.
function labeledExtract(suiteId, salt, label, ikm) {
  return extract(sha256, concat(VERSION_LABEL, suiteId, utf8(label), ikm), salt);
}

function labeledExpand(suiteId, prk, label, info, length) {
  const labeledInfo = concat(i2osp(length, 2), VERSION_LABEL, suiteId, utf8(label), info);
  return expand(sha256, prk, labeledInfo, length);
}

// Section 4.1: DHKEM. For X25519, SerializePublicKey is the identity.
function extractAndExpand(dh, kemContext) {
  const eaePrk = labeledExtract(KEM_SUITE_ID, EMPTY, 'eae_prk', dh);
  return labeledExpand(KEM_SUITE_ID, eaePrk, 'shared_secret', kemContext, N_SECRET);
}

function encap(pkR, skE) {
  const pkE = x25519.getPublicKey(skE);
  // Throws for a low-order public key, whose shared secret would be all zeros.
  const dh = x25519.getSharedSecret(skE, pkR);
  const enc = pkE;
  const kemContext = concat(enc, pkR);
  return { sharedSecret: extractAndExpand(dh, kemContext), enc };
}

// Section 5.1: the key schedule in base mode (no PSK, so psk and psk_id are empty).
function keySchedule(sharedSecret, info) {
  const pskIdHash = labeledExtract(HPKE_SUITE_ID, EMPTY, 'psk_id_hash', EMPTY);
  const infoHash = labeledExtract(HPKE_SUITE_ID, EMPTY, 'info_hash', info);
  const keyScheduleContext = concat(Uint8Array.of(MODE_BASE), pskIdHash, infoHash);
  const secret = labeledExtract(HPKE_SUITE_ID, sharedSecret, 'secret', EMPTY);
  return {
    keyScheduleContext,
    secret,
    key: labeledExpand(HPKE_SUITE_ID, secret, 'key', keyScheduleContext, N_K),
    baseNonce: labeledExpand(HPKE_SUITE_ID, secret, 'base_nonce', keyScheduleContext, N_N),
    exporterSecret: labeledExpand(HPKE_SUITE_ID, secret, 'exp', keyScheduleContext, N_H),
  };
}

// Sections 5.2 and 5.3: the sender's context.
class SenderContext {
  constructor(schedule) {
    this.key = schedule.key;
    this.baseNonce = schedule.baseNonce;
    this.exporterSecret = schedule.exporterSecret;
    this.seq = 0;
  }

  computeNonce() {
    const seqBytes = i2osp(this.seq, N_N);
    const nonce = new Uint8Array(N_N);
    for (let i = 0; i < N_N; i++) nonce[i] = this.baseNonce[i] ^ seqBytes[i];
    return nonce;
  }

  seal(aad, pt) {
    const ct = chacha20poly1305(this.key, this.computeNonce(), aad).encrypt(pt);
    if (this.seq >= Number.MAX_SAFE_INTEGER) throw new Error('message limit reached');
    this.seq += 1;
    return ct;
  }

  export(exporterContext, length) {
    return labeledExpand(HPKE_SUITE_ID, this.exporterSecret, 'sec', exporterContext, length);
  }
}

export function randomBytes(length) {
  const out = new Uint8Array(length);
  crypto.getRandomValues(out);
  return out;
}

// Section 5.1.1: SetupBaseS. `skE` is the ephemeral private key; it is random unless a
// test passes a fixed one. Random bytes serve as the private key directly; X25519 clamps
// them, as it does the output of DeriveKeyPair.
export function setupBaseSender(pkR, info, skE = randomBytes(N_SK)) {
  if (!(pkR instanceof Uint8Array) || pkR.length !== N_PK) throw new Error('invalid recipient key');
  if (!(skE instanceof Uint8Array) || skE.length !== N_SK) throw new Error('invalid ephemeral key');
  const { sharedSecret, enc } = encap(pkR, skE);
  const schedule = keySchedule(sharedSecret, info);
  return { enc, context: new SenderContext(schedule), sharedSecret, schedule };
}

// ---------------------------------------------------------------------------
// The upload. There are two kinds, both posted to /upload and sealed the same way, each
// with a fresh sender context, to the same key and with the same code: first the profile,
// then, if the profile needs it, the sign-in details. The version byte names the kind; it
// opens the body, is part of the additional data and opens the message as well.
//
// Body:    version (1 byte) | recipient public key (32) | enc (32) | ciphertext
//          The ciphertext is the HPKE seal of the message; its additional data is the
//          version and the recipient public key.
// Profile: version UPLOAD_VERSION (1) | file name length (2) | file name |
//          typed name length (2) | typed name | file length (4) | file; lengths
//          big-endian, names in UTF-8.
// Sign-in: version CREDENTIALS_VERSION (1) | for the user name, the password and the
//          password of the private key in turn: presence (1: 0 absent, 1 present) and,
//          when present, length (2, big-endian) and UTF-8 bytes | zeros up to the next
//          multiple of CREDENTIALS_BLOCK bytes in all, so that the length of the values
//          does not show. An absent value is not the same as an empty one.
// info:    INFO_LABEL followed by the six-digit code. The code is never sent.
// Answer:  JSON {"sealed": base64(nonce (12) | ChaCha20-Poly1305 ciphertext and tag)},
//          under a key exported from the same HPKE context with ANSWER_LABEL; or, when
//          the upload could not be opened, JSON {"error": reason} in the clear.
//          Sealed: {"result": "accepted"}, for a profile with "signIn" when it asks for
//          anything: {"userName", "password", "keyPassword", "staticChallenge",
//          "savingAllowed"} as booleans and "fixedUserName" when the profile fixes the
//          user name. Or {"result": "refused", "reason": ...}; "invalid-sign-in" for
//          sign-in details that are too long or hold control characters.
//          In the clear: "bad-request" (400), "wrong-code" (403), "already-received"
//          (409, a profile while one is under review), "sign-in-not-expected" (409,
//          sign-in details while none are expected), "code-expired" (410, sealed to an
//          earlier key, or the fifth wrong code), "too-many-attempts" (429, during the
//          pause after a code was given up for wrong codes; not opened).

export const UPLOAD_VERSION = 1;
export const CREDENTIALS_VERSION = 2;
export const CREDENTIALS_BLOCK = 256;
// The most characters in one sign-in value, as the Apple TV accepts them, and the most
// UTF-8 bytes such a value can take.
export const MAX_CREDENTIAL_CHARACTERS = 512;
export const MAX_CREDENTIAL_BYTES = 4 * MAX_CREDENTIAL_CHARACTERS;
export const INFO_LABEL = 'profile-upload v1 code ';
export const ANSWER_LABEL = 'profile-upload v1 answer';
export const MAX_NAME_BYTES = 1024;
export const CODE_PATTERN = /^[0-9]{6}$/;

// `text` cut at a code point so that its UTF-8 form fits `maxBytes`.
export function truncateUtf8(text, maxBytes) {
  let bytes = utf8(text);
  if (bytes.length <= maxBytes) return bytes;
  let out = '';
  let size = 0;
  for (const character of text) {
    const length = utf8(character).length;
    if (size + length > maxBytes) break;
    out += character;
    size += length;
  }
  return utf8(out);
}

export function encodeMessage(fileBytes, fileName, typedName) {
  const name = truncateUtf8(fileName, MAX_NAME_BYTES);
  const typed = truncateUtf8(typedName, MAX_NAME_BYTES);
  if (fileBytes.length > 0xffffffff) throw new Error('file too large');
  return concat(Uint8Array.of(UPLOAD_VERSION), i2osp(name.length, 2), name, i2osp(typed.length, 2), typed,
    i2osp(fileBytes.length, 4), fileBytes);
}

// Each value is a string or absent (undefined or null).
export function encodeCredentials({ userName, password, keyPassword }) {
  const parts = [Uint8Array.of(CREDENTIALS_VERSION)];
  for (const value of [userName, password, keyPassword]) {
    if (value === undefined || value === null) {
      parts.push(Uint8Array.of(0));
      continue;
    }
    const bytes = utf8(String(value));
    if (bytes.length > MAX_CREDENTIAL_BYTES) throw new Error('value too long');
    parts.push(Uint8Array.of(1), i2osp(bytes.length, 2), bytes);
  }
  const message = concat(...parts);
  const padding = (CREDENTIALS_BLOCK - message.length % CREDENTIALS_BLOCK) % CREDENTIALS_BLOCK;
  return concat(message, new Uint8Array(padding));
}

function sealMessage(version, publicKey, code, message, ephemeralKey) {
  if (!CODE_PATTERN.test(code)) throw new Error('invalid code');
  const info = utf8(INFO_LABEL + code);
  const { enc, context } = setupBaseSender(publicKey, info, ephemeralKey);
  const header = concat(Uint8Array.of(version), publicKey);
  const ciphertext = context.seal(header, message);
  return {
    body: concat(header, enc, ciphertext),
    answerKey: context.export(utf8(ANSWER_LABEL), 32),
  };
}

// Encrypts a file and its names to the Apple TV's key. Returns the request body and the
// key for the answer. `ephemeralKey` is for tests only.
export function sealUpload({ publicKey, code, fileBytes, fileName, typedName, ephemeralKey }) {
  return sealMessage(UPLOAD_VERSION, publicKey, code, encodeMessage(fileBytes, fileName, typedName), ephemeralKey);
}

// Encrypts the sign-in details to the same key with the same code, in a new context.
export function sealCredentials({ publicKey, code, userName, password, keyPassword, ephemeralKey }) {
  return sealMessage(CREDENTIALS_VERSION, publicKey, code, encodeCredentials({ userName, password, keyPassword }),
    ephemeralKey);
}

export function base64ToBytes(text) {
  const binary = atob(text);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

export function bytesToBase64(bytes) {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  }
  return btoa(binary);
}

// Opens a sealed answer; throws if it was not sealed with `answerKey`.
export function openAnswer(answerKey, sealed) {
  const bytes = base64ToBytes(sealed);
  if (bytes.length < 12 + 16) throw new Error('answer too short');
  const plaintext = chacha20poly1305(answerKey, bytes.subarray(0, 12)).decrypt(bytes.subarray(12));
  return JSON.parse(new TextDecoder().decode(plaintext));
}
