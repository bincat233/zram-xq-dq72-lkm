// webroot/common.js —— 三个页面共用的 JS。
// 提供 MOD / exec() / toast() / parseConf()；页面自己的逻辑放各自 <script> 里。
// exec 是回调式 ksu.exec 的 Promise 封装，8 秒超时。

var MOD = '/data/adb/modules/zram_xq_dq72';
var _cbSeq = 0;

// ---------------- 日志系统 ----------------
// exec 调用与脚本错误自动记录到 localStorage 环形缓冲（刷新/切页不丢）。
// 查看页：log.html。开关存 localStorage.webui_log_on（默认开，error 级别始终记录）。

var _LOG_KEY = 'webui_log';
var _LOG_ON_KEY = 'webui_log_on';
var _LOG_CAP = 300;

// 三层日志通道：
//   1. 内存环形缓冲（log.html 本次页面可见）
//   2. localStorage（尽力而为；实测部分管理器 WebView 里不可写）
//   3. 模块目录 webui.log（主通道：经 ksu.exec 追加，缓冲 1s 合并写入；
//      adb cat 可直接读，最可靠）
var _memLog = [];
var _storageOk = null;
var _logQueue = [];
var _flushTimer = null;
var _flushing = false;
var _quiet = false;   // flush 自己的 exec 不记日志

function _storageWrite(key, val) {
  try {
    localStorage.setItem(key, val);
    _storageOk = true;
    return true;
  } catch (e) {
    _storageOk = false;
    return false;
  }
}

function logEnabled() {
  var v = null;
  try { v = localStorage.getItem(_LOG_ON_KEY); } catch (e) {}
  return v !== '0';
}

function _shEscape(s) {
  return "'" + String(s).replace(/\\/g, '\\\\').replace(/'/g, "'\\''") + "'";
}

function _flushLog() {
  _flushTimer = null;
  if (_flushing || !_logQueue.length) return;
  var batch = _logQueue.splice(0, _logQueue.length);
  _flushing = true;
  var args = batch.map(function (e) {
    return _shEscape(e.t + ' ' + e.level + ' ' + e.msg);
  }).join(' ');
  var cmd = "printf '%s\\n' " + args + ' >> ' + MOD + "/webui.log";
  // 日志 flush 自己的 exec 不再记日志，否则命令里的转义符会污染日志内容，
  // 且"记录 → 触发 flush → 再记录"会滚雪球
  _quiet = true;
  exec(cmd).then(function () {
    _quiet = false;
    _flushing = false;
    if (_logQueue.length) _scheduleFlush();
  }).catch(function () {
    _quiet = false;
    _flushing = false;
    // exec 通道本身坏了：条目还在内存里，log.html 页内仍可见
  });
}

function _scheduleFlush() {
  if (_flushTimer || _flushing) return;
  _flushTimer = setTimeout(_flushLog, 1000);
}

// level: 'info' | 'error'。error 不受开关限制，永远记录。
// 单条截断到 300 字符，防止超长命令占满缓冲。
function dbg(msg, level) {
  level = level || 'info';
  if (_quiet) return;
  if (level !== 'error' && !logEnabled()) return;
  msg = String(msg);
  if (msg.length > 300) msg = msg.slice(0, 300) + '…(截断)';
  var entry = { t: new Date().toISOString().slice(11, 23), level: level, msg: msg };
  _memLog.push(entry);
  while (_memLog.length > _LOG_CAP) _memLog.shift();
  _logQueue.push(entry);
  _scheduleFlush();
  if (_storageOk !== false) {
    var arr;
    try { arr = JSON.parse(localStorage.getItem(_LOG_KEY) || '[]'); } catch (e) { arr = []; }
    arr.push(entry);
    while (arr.length > _LOG_CAP) arr.shift();
    _storageWrite(_LOG_KEY, JSON.stringify(arr));
  }
  try { console.log('[webui]' + (level === 'error' ? '!' : ''), msg); } catch (e) {}
}

function getLogs() {
  if (_storageOk === false || (_storageOk === null && !_memLog.length)) {
    try { return JSON.parse(localStorage.getItem(_LOG_KEY) || '[]'); } catch (e) { return []; }
  }
  return _memLog.slice();
}

function clearLogs() {
  _memLog = [];
  _logQueue = [];
  try { localStorage.setItem(_LOG_KEY, '[]'); } catch (e) {}
  exec('echo -n > ' + MOD + '/webui.log');
}

function setLogEnabled(on) {
  _storageWrite(_LOG_ON_KEY, on ? '1' : '0');
}

// 全局脚本错误兜底（error 级别，不受开关限制）
window.onerror = function (msg, src, line) {
  dbg('脚本错误: ' + msg + ' @line ' + line, 'error');
};

// ---------------- exec（带调用日志） ----------------

function exec(cmd) {
  var t0 = Date.now();
  dbg('exec: ' + cmd);
  return new Promise(function (resolve, reject) {
    if (!window.ksu || typeof window.ksu.exec !== 'function') {
      dbg('exec 拒绝: window.ksu=' + (typeof window.ksu) +
          ' ksu.exec=' + (window.ksu ? typeof window.ksu.exec : '-'), 'error');
      reject(new Error('ksu.exec 不可用'));
      return;
    }
    var name = 'cb' + (++_cbSeq);
    var done = false;
    var timer = setTimeout(function () {
      if (done) return;
      done = true;
      dbg('exec 超时(8s): ' + cmd, 'error');
      resolve({ errno: -2, stdout: '', stderr: 'timeout' });
    }, 8000);
    window[name] = function (errno, stdout, stderr) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      try { delete window[name]; } catch (e) { window[name] = undefined; }
      var ms = Date.now() - t0;
      dbg('exec 回调(' + ms + 'ms) errno=' + errno +
          ' stderr=' + (stderr || '').slice(0, 200) + ' :: ' + cmd);
      resolve({ errno: Number(errno), stdout: stdout || '', stderr: stderr || '' });
    };
    try {
      window.ksu.exec(cmd, '{}', name);
    } catch (e) {
      clearTimeout(timer);
      dbg('exec 抛异常: ' + e.message, 'error');
      reject(e);
    }
  });
}

function toast(msg, isError, ms) {
  var t = document.getElementById('toast');
  t.textContent = msg;
  t.className = isError ? 'toast error' : 'toast';
  t.style.display = 'block';
  clearTimeout(t._h);
  t._h = setTimeout(function () { t.style.display = 'none'; }, ms || 2800);
}

// 把 config.conf 的 key=value 文本解析成对象
function parseConf(text) {
  var o = {};
  (text || '').split('\n').forEach(function (line) {
    line = line.replace(/\r$/, '');
    if (/^\s*#/.test(line) || !/=/.test(line)) return;
    var i = line.indexOf('=');
    var k = line.slice(0, i).trim();
    var v = line.slice(i + 1).trim();
    if (k) o[k] = v;
  });
  return o;
}
