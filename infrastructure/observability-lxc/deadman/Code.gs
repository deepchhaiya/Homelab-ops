/**
 * Dead-man switch for the homelab alerting pipeline (Google Apps Script web app).
 *
 * Grafana's always-firing heartbeat rule POSTs here about every 5 minutes. This script
 * stores only the time (and the body length, to prove the payload stays trivial); the body
 * is discarded. A time trigger e-mails when the pings stop, repeats hourly while they stay
 * away, and says when they return.
 *
 * Script properties (Project Settings > Script properties), never committed:
 *   TOKEN        long random string; the ping URL ends in ?token=<TOKEN>
 *   ALERT_EMAIL  where to send the mail
 *
 * Setup: add the two properties, run setup() once, then deploy as a web app
 * (Execute as: Me, Who has access: Anyone). Setup clicks are in the observability README.
 */
const STALE_MS = 15 * 60 * 1000;  // silent this long = down
const REPEAT_MS = 60 * 60 * 1000; // repeat while still down (MailApp allows 100 a day)

function doPost(e) {
  const props = PropertiesService.getScriptProperties();
  const token = props.getProperty('TOKEN');
  if (token && e && e.parameter && e.parameter.token === token) {
    props.setProperties({
      LAST_SEEN: String(Date.now()),
      LAST_BYTES: String(e.postData ? e.postData.length : 0),
    });
  }
  // Same answer for a wrong token. The caller is redirected (302) to fetch it.
  return ContentService.createTextOutput('ok');
}

/** Time trigger, every 5 minutes. State changes only after the mail was accepted. */
function check() {
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(30 * 1000)) return;
  try {
    const props = PropertiesService.getScriptProperties();
    const now = Date.now();
    const lastSeen = Number(props.getProperty('LAST_SEEN') || 0);
    const alertedAt = Number(props.getProperty('ALERTED_AT') || 0);

    if (now - lastSeen > STALE_MS) {
      if (alertedAt && now - alertedAt < REPEAT_MS) return;
      send_(
        '[DOWN] Homelab alerting has gone silent',
        'No heartbeat since ' + time_(lastSeen) + '.\n' +
          'Grafana/CT405, its host, the internet link or the power is down, so Grafana ' +
          'alerts are not reaching you.'
      );
      props.setProperty('ALERTED_AT', String(now));
    } else if (alertedAt) {
      send_('[RECOVERED] Homelab heartbeat is back', 'Heartbeat received at ' + time_(lastSeen) + '.');
      props.deleteProperty('ALERTED_AT');
    }
  } finally {
    lock.releaseLock();
  }
}

/** Run once by hand: installs the trigger and sends a confirmation mail. */
function setup() {
  const props = PropertiesService.getScriptProperties();
  if (!props.getProperty('TOKEN') || !props.getProperty('ALERT_EMAIL')) {
    throw new Error('Add the TOKEN and ALERT_EMAIL script properties first.');
  }
  ScriptApp.getProjectTriggers()
    .filter((t) => t.getHandlerFunction() === 'check')
    .forEach((t) => ScriptApp.deleteTrigger(t));
  props.setProperty('LAST_SEEN', String(Date.now())); // no ping at all also alerts
  props.deleteProperty('ALERTED_AT');
  ScriptApp.newTrigger('check').timeBased().everyMinutes(5).create();
  send_('Homelab dead-man switch armed', 'You will get a mail if no heartbeat arrives for 15 minutes.');
}

function send_(subject, body) {
  MailApp.sendEmail(PropertiesService.getScriptProperties().getProperty('ALERT_EMAIL'), subject, body);
}

function time_(ms) {
  return ms ? Utilities.formatDate(new Date(ms), 'America/Chicago', 'MMM d HH:mm z') : 'never';
}
