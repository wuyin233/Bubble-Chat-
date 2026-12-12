const http = require('http');
const crypto = require('crypto');
const fs = require('fs');

// In-memory stores
const pairingCodes = new Map();  // code -> { creatorId, channelId, expiresAt }
const channels = new Map();       // channelId -> { peerA, peerB, status }
const channelEvents = new Map();  // channelId -> [{ type, ..., ts }]
const lobbyUsers = new Map();     // deviceId -> { deviceId, message, ts }
const lobbyInvites = new Map();   // inviteId -> { id, from, to, message, status, channelId, ts }

function addEvent(channelId, event) {
  if (!channelEvents.has(channelId)) channelEvents.set(channelId, []);
  var arr = channelEvents.get(channelId);
  event.ts = Date.now();
  arr.push(event);
  // Clean events older than 60s
  var cutoff = Date.now() - 60000;
  while (arr.length > 0 && arr[0].ts < cutoff) arr.shift();
}

// Clean expired lobby users (60s without refresh) and invites (60s)
function cleanLobby() {
  var now = Date.now();
  var userCutoff = now - 60000;
  for (var [id, u] of lobbyUsers) {
    if (u.ts < userCutoff) lobbyUsers.delete(id);
  }
  var inviteCutoff = now - 60000;
  for (var [id, inv] of lobbyInvites) {
    if (inv.ts < inviteCutoff) lobbyInvites.delete(id);
  }
}

// Periodic global cleanup: runs every 60s to sweep stale data that would
// otherwise leak (expired pairing codes, orphaned event arrays, etc.).
function cleanStaleData() {
  var now = Date.now();

  // Expired pairing codes (5 min TTL)
  for (var [code, p] of pairingCodes) {
    if (p.expiresAt < now) {
      channels.delete(p.channelId);
      channelEvents.delete(p.channelId);
      pairingCodes.delete(code);
    }
  }

  // Orphaned channel event arrays (channel deleted but events not yet cleaned
  // by the 15s setTimeout — sweep any older than 60s with no recent activity)
  for (var [cid, arr] of channelEvents) {
    if (!channels.has(cid)) {
      if (arr.length === 0) {
        channelEvents.delete(cid);
      } else if (now - arr[arr.length - 1].ts > 60000) {
        channelEvents.delete(cid);
      }
    }
  }

  // Lobby + invites
  cleanLobby();
}
setInterval(cleanStaleData, 60000);

const server = http.createServer((req, res) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  if (req.method === 'OPTIONS') { res.writeHead(204); res.end(); return; }

  const url = new URL(req.url, 'http://' + req.headers.host);
  const path = url.pathname;
  let body = '';
  req.on('data', function (c) { body += c; });
  req.on('end', function () {
    var data = {};
    try { data = body ? JSON.parse(body) : {}; } catch (_) {}

    // --- health check ---
    if (path === '/health') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ status: 'ok', channels: channels.size }));
      return;
    }

    // --- download page (root) ---
    if (path === '/' && req.method === 'GET') {
      var sc = url.searchParams.get('sharecode') || '';
      var html = '<!DOCTYPE html><html><head><meta charset="utf-8">'
        + '<meta name="viewport" content="width=device-width, initial-scale=1">'
        + '<title>Bubble Chat</title><style>'
        + 'body{margin:0;background:#0d0d1a;color:#fff;font-family:system-ui,sans-serif;'
        + 'display:flex;flex-direction:column;align-items:center;justify-content:center;'
        + 'min-height:100vh;padding:20px;box-sizing:border-box}'
        + 'h1{font-size:28px;margin:0 0 8px;background:linear-gradient(135deg,#6c5ce7,#a29bfe);'
        + '-webkit-background-clip:text;-webkit-text-fill-color:transparent}'
        + 'p{color:rgba(255,255,255,.5);font-size:14px;margin:0 0 32px}'
        + 'a{display:inline-block;padding:16px 40px;background:#6c5ce7;color:#fff;'
        + 'text-decoration:none;border-radius:40px;font-size:18px;font-weight:600;'
        + 'box-shadow:0 8px 24px rgba(108,92,231,.4)}'
        + '.v{margin-top:24px;color:rgba(255,255,255,.3);font-size:12px}'
        + '</style></head><body>'
        + '<h1>Bubble Chat</h1>'
        + '<p>液体泡泡聊天 · 倾斜手机体验</p>'
        + (sc ? '<a href="/apk?sharecode=' + sc + '">下载 APK</a>' : '<p style="color:#e74c3c">缺少访问码</p>')
        + '<div class="v">v1.1 · Android</div>'
        + '</body></html>';
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(html);
      return;
    }

    // --- APK download ---
    if (path === '/apk' && req.method === 'GET') {
      var apkFile = __dirname + '/bubble-chat-proto.apk';
      fs.stat(apkFile, function (err, stats) {
        if (err) {
          res.writeHead(404, { 'Content-Type': 'text/plain' });
          res.end('APK not found');
          return;
        }
        res.writeHead(200, {
          'Content-Type': 'application/vnd.android.package-archive',
          'Content-Disposition': 'attachment; filename="bubble-chat-proto.apk"',
          'Content-Length': stats.size
        });
        fs.createReadStream(apkFile).pipe(res);
      });
      return;
    }

    // --- create pairing code ---
    if (path === '/pair/create' && req.method === 'POST') {
      var code = crypto.randomBytes(3).toString('hex').toUpperCase();
      var channelId = crypto.randomUUID();
      pairingCodes.set(code, {
        creatorId: data.deviceId || 'anon',
        channelId: channelId,
        expiresAt: Date.now() + 5 * 60 * 1000
      });
      channels.set(channelId, {
        peerA: data.deviceId || 'anon',
        peerB: null,
        status: 'active'
      });
      channelEvents.set(channelId, []);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ code: code, channelId: channelId }));
      return;
    }

    // --- join pairing ---
    if (path === '/pair/join' && req.method === 'POST') {
      var pairing = pairingCodes.get(data.code);
      if (!pairing || pairing.expiresAt < Date.now()) {
        res.writeHead(404, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'code_invalid' }));
        return;
      }
      var ch = channels.get(pairing.channelId);
      ch.peerB = data.deviceId || 'anon';
      pairingCodes.delete(data.code);
      addEvent(pairing.channelId, { type: 'paired' });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ channelId: pairing.channelId }));
      return;
    }

    // --- unbind ---
    if (path === '/pair/unbind' && req.method === 'POST') {
      var ch2 = channels.get(data.channelId);
      if (ch2) {
        addEvent(data.channelId, { type: 'unbind' });
        channels.delete(data.channelId);
        // Delay event cleanup so the peer can still poll and receive the
        // unbind event (polling interval is 1.5s, 15s is plenty).
        var unbindCid = data.channelId;
        setTimeout(function () { channelEvents.delete(unbindCid); }, 15000);
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    // --- send message ---
    if (path === '/msg/send' && req.method === 'POST') {
      addEvent(data.channelId, {
        type: 'message',
        senderId: data.senderId || 'anon',
        text: data.text || ''
      });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    // --- poll for events (short poll: return immediately) ---
    if (path === '/msg/poll' && req.method === 'GET') {
      var cid = url.searchParams.get('channel_id');
      var since = parseInt(url.searchParams.get('since') || '0', 10);

      // Channel doesn't exist — peer already unbound (possibly while we
      // were offline). Return an unbind event so the client knows to go
      // back to pairing instead of silently sitting in a dead chat.
      if (!channels.has(cid)) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ events: [{ type: 'unbind', ts: Date.now() }] }));
        return;
      }

      var arr = channelEvents.get(cid) || [];
      var newEvents = arr.filter(function (e) { return e.ts > since; });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ events: newEvents }));
      return;
    }

    // ===================== LOBBY =====================

    // --- broadcast: join / refresh presence in lobby ---
    if (path === '/lobby/broadcast' && req.method === 'POST') {
      cleanLobby();
      var did = data.deviceId || 'anon';
      lobbyUsers.set(did, {
        deviceId: did,
        message: (data.message || '').substring(0, 200),
        ts: Date.now()
      });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    // --- unbroadcast: leave lobby ---
    if (path === '/lobby/unbroadcast' && req.method === 'POST') {
      lobbyUsers.delete(data.deviceId || 'anon');
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    // --- list lobby users ---
    if (path === '/lobby/list' && req.method === 'GET') {
      cleanLobby();
      var selfId = url.searchParams.get('device_id') || '';
      var list = [];
      for (var [id, u] of lobbyUsers) {
        if (id !== selfId) list.push(u);
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ users: list }));
      return;
    }

    // --- invite: send pairing request to a lobby user ---
    if (path === '/lobby/invite' && req.method === 'POST') {
      cleanLobby();
      var fromId = data.fromDeviceId || 'anon';
      var toId = data.toDeviceId || '';
      // Target must still be in lobby
      if (!lobbyUsers.has(toId)) {
        res.writeHead(404, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'user_offline' }));
        return;
      }
      var inviteId = crypto.randomUUID();
      lobbyInvites.set(inviteId, {
        id: inviteId,
        from: fromId,
        to: toId,
        message: (data.message || '').substring(0, 200),
        status: 'pending',
        channelId: null,
        ts: Date.now()
      });
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ inviteId: inviteId }));
      return;
    }

    // --- poll invites: returns invites related to this device ---
    if (path === '/lobby/poll' && req.method === 'GET') {
      cleanLobby();
      var pollDid = url.searchParams.get('device_id') || '';
      var pollSince = parseInt(url.searchParams.get('since') || '0', 10);
      var myInvites = [];
      for (var [id, inv] of lobbyInvites) {
        if ((inv.from === pollDid || inv.to === pollDid) && inv.ts > pollSince) {
          myInvites.push(inv);
        }
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ invites: myInvites }));
      return;
    }

    // --- accept invite: create channel, notify via invite status ---
    if (path === '/lobby/accept' && req.method === 'POST') {
      var accInv = lobbyInvites.get(data.inviteId);
      if (!accInv || accInv.status !== 'pending') {
        res.writeHead(404, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'invite_invalid' }));
        return;
      }
      if (accInv.to !== (data.deviceId || 'anon')) {
        res.writeHead(403, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'not_your_invite' }));
        return;
      }
      var lobbyChannelId = crypto.randomUUID();
      channels.set(lobbyChannelId, {
        peerA: accInv.from,
        peerB: accInv.to,
        status: 'active'
      });
      channelEvents.set(lobbyChannelId, []);
      accInv.status = 'accepted';
      accInv.channelId = lobbyChannelId;
      accInv.ts = Date.now(); // refresh so the inviter can poll it
      // Remove both from lobby
      lobbyUsers.delete(accInv.from);
      lobbyUsers.delete(accInv.to);
      // Delete the invite after 10s — enough time for the inviter to poll
      // the 'accepted' status, but prevents stale invites from re-pairing
      // after a subsequent unbind.
      var delId = data.inviteId;
      setTimeout(function () { lobbyInvites.delete(delId); }, 10000);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ channelId: lobbyChannelId }));
      return;
    }

    // --- reject invite ---
    if (path === '/lobby/reject' && req.method === 'POST') {
      var rejInv = lobbyInvites.get(data.inviteId);
      if (rejInv && rejInv.status === 'pending') {
        rejInv.status = 'rejected';
        rejInv.ts = Date.now();
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
      return;
    }

    res.writeHead(404);
    res.end('Not found');
  });
});

var PORT = process.env.PORT || 3000;
server.listen(PORT, '0.0.0.0', function () {
  console.log('Bubble Chat server on port ' + PORT);
});
