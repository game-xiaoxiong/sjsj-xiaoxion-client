'use strict';

// ASCII envelope avoids Pepper ExternalInterface's extra string interpretation.
// Plain JSON stays supported for previously built hook.swf versions.
const PREFIX = 'myt-json-v1:';
function isEncoded(text) { return typeof text === 'string' && text.indexOf(PREFIX) === 0; }
function parse(text) {
  return JSON.parse(isEncoded(text) ? decodeURIComponent(text.slice(PREFIX.length)) : text);
}
function stringify(value, encoded) {
  const json = JSON.stringify(value);
  return encoded ? PREFIX + encodeURIComponent(json) : json;
}
module.exports = { parse: parse, stringify: stringify, isEncoded: isEncoded };
