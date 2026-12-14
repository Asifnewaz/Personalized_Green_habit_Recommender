/**
 * Home Energy Coach – habit-relevance survey collector.
 *
 * Paste this into Extensions → Apps Script of the Google Sheet that should
 * hold the responses, then deploy it as a web app (see README.md).
 * Each survey submission becomes one row in the sheet "responses".
 */

const SHEET_NAME = 'responses';
const MAX_BODY_BYTES = 20000;   // a real response is about 2 KB

function doPost(e) {
  const lock = LockService.getScriptLock();
  lock.waitLock(10000);          // one write at a time, so rows never mix
  try {
    if (!e || !e.postData || !e.postData.contents) return reply_(false, 'empty');
    if (e.postData.contents.length > MAX_BODY_BYTES) return reply_(false, 'too large');

    const data = JSON.parse(e.postData.contents);
    // Only store answers from people who confirmed both consent points.
    if (data.consent_age !== true || data.consent_use !== true) return reply_(false, 'no consent');

    const ss = SpreadsheetApp.getActiveSpreadsheet();
    const sheet = ss.getSheetByName(SHEET_NAME) || ss.insertSheet(SHEET_NAME);

    // Header row grows automatically if a later survey version adds columns.
    let headers = sheet.getLastRow() > 0
      ? sheet.getRange(1, 1, 1, sheet.getLastColumn()).getValues()[0]
      : [];
    const newKeys = Object.keys(data).filter(k => headers.indexOf(k) === -1);
    if (newKeys.length) {
      headers = headers.concat(newKeys);
      sheet.getRange(1, 1, 1, headers.length).setValues([headers]);
      sheet.setFrozenRows(1);
    }

    const row = headers.map(h => clean_(data[h]));
    sheet.appendRow(row);
    return reply_(true, 'saved');
  } catch (err) {
    return reply_(false, String(err));
  } finally {
    lock.releaseLock();
  }
}

/** Stops text that starts with = + - @ from being run as a spreadsheet formula. */
function clean_(value) {
  if (value === undefined || value === null) return '';
  if (typeof value === 'string' && /^[=+\-@]/.test(value)) return "'" + value;
  if (typeof value === 'string') return value.slice(0, 200);
  return value;
}

function reply_(ok, message) {
  return ContentService
    .createTextOutput(JSON.stringify({ ok: ok, message: message }))
    .setMimeType(ContentService.MimeType.JSON);
}
