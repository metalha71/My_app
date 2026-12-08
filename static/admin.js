(function () {
  'use strict';
  var token = '';
  var $ = function (id) { return document.getElementById(id); };
  function authHeaders(extra) {
    var h = Object.assign({}, extra || {});
    if (token) h.Authorization = 'Bearer ' + token;
    return h;
  }
  async function api(url, options) {
    options = options || {};
    var response = await fetch(url, Object.assign({}, options, {headers: authHeaders(options.headers)}));
    var data = {};
    try { data = await response.json(); } catch (_) {}
    if (!response.ok) throw new Error(data.detail || 'Request failed (' + response.status + ')');
    return data;
  }
  function show(id, yes) { $(id).classList.toggle('hidden', !yes); }
  function message(id, text) { $(id).textContent = text || ''; }
  function date(value) {
    if (!value) return '—';
    try { return new Date(Number(value) * 1000).toLocaleString('bn-BD'); } catch (_) { return '—'; }
  }
  async function loadDashboard() {
    var summary = await api('/api/admin/summary');
    $('totalUsers').textContent = summary.total_users || 0;
    $('bannedUsers').textContent = summary.banned_users || 0;
    $('version').value = summary.version || '2.1.0';
    $('releaseNotes').value = summary.release_notes || '';
    var data = await api('/api/admin/users');
    var body = $('usersBody');
    body.textContent = '';
    (data.users || []).forEach(function (user) {
      var tr = document.createElement('tr');
      [user.id, user.identifier, date(user.created_at), user.banned ? 'Blocked' : 'Active'].forEach(function (value) {
        var td = document.createElement('td'); td.textContent = value; tr.appendChild(td);
      });
      var action = document.createElement('td');
      var btn = document.createElement('button');
      btn.type = 'button'; btn.className = user.banned ? '' : 'danger';
      btn.textContent = user.banned ? 'Unblock' : 'Block';
      btn.addEventListener('click', async function () {
        btn.disabled = true;
        try {
          await api('/api/admin/users/' + encodeURIComponent(user.id), {
            method: 'PATCH', headers: {'Content-Type':'application/json'},
            body: JSON.stringify({banned: !user.banned})
          });
          await loadDashboard();
        } catch (e) { alert(e.message); btn.disabled = false; }
      });
      action.appendChild(btn); tr.appendChild(action); body.appendChild(tr);
    });
  }
  $('loginForm').addEventListener('submit', async function (e) {
    e.preventDefault(); message('loginMsg', 'লগইন হচ্ছে...');
    try {
      var result = await api('/api/admin/login', {
        method: 'POST', headers: {'Content-Type':'application/json'},
        body: JSON.stringify({password: $('adminPass').value})
      });
      token = result.access_token || '';
      sessionStorage.setItem('ft_admin_token', token);
      await loadDashboard();
      show('loginBox', false); show('dashboard', true); message('loginMsg', '');
    } catch (err) { message('loginMsg', err.message); }
  });
  $('logoutBtn').addEventListener('click', function () {
    token = ''; sessionStorage.removeItem('ft_admin_token');
    show('dashboard', false); show('loginBox', true); $('adminPass').value = '';
  });
  $('settingsForm').addEventListener('submit', async function (e) {
    e.preventDefault(); message('settingsMsg', 'সেভ হচ্ছে...');
    var button = $('settingsForm').querySelector('button[type="submit"],button:not([type])');
    if (button) button.disabled = true;
    try {
      var result = await api('/api/admin/settings', {method:'POST',body:new FormData($('settingsForm'))});
      message('settingsMsg', 'আপডেট সফল হয়েছে। Version: ' + (result.version || ''));
      await loadDashboard();
    } catch (err) { message('settingsMsg', 'সমস্যা: ' + err.message); }
    finally { if (button) button.disabled = false; }
  });
  (async function restore() {
    try {
      token = sessionStorage.getItem('ft_admin_token') || '';
      if (!token) return;
      await loadDashboard(); show('loginBox', false); show('dashboard', true);
    } catch (_) { token = ''; sessionStorage.removeItem('ft_admin_token'); }
  })();
})();