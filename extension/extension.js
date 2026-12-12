const vscode = require('vscode');
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');

const VIEW_ID = 'tokenTrackerView';
const PANEL_TITLE = 'Token Tracker 用量看板';
// 兜底目录：正常情况下由安装脚本写入的 root.txt 决定，换机器也不用改代码
const DEFAULT_ROOT = path.join(require('os').homedir(), 'TraeTokenTracker');

let statusBarItem;
let provider;
let panel;
let output;
let watchTimer;
let collecting = false;

function log(message) {
    if (output) {
        output.appendLine('[' + new Date().toLocaleString('zh-CN') + '] ' + message);
    }
}

function getRoot() {
    const value = vscode.workspace.getConfiguration('tokenTracker').get('dataDir');
    if (value && String(value).trim()) {
        return String(value).trim();
    }
    // 安装扩展时写入的安装目录，跟随当前项目位置，避免换机器/换盘符后找不到采集脚本
    try {
        const marker = fs.readFileSync(path.join(__dirname, 'root.txt'), 'utf8').replace(/^\uFEFF/, '').trim();
        if (marker) {
            return marker;
        }
    } catch (err) { }
    return DEFAULT_ROOT;
}

function getDataPath() {
    return path.join(getRoot(), 'data.json');
}

function readData() {
    try {
        const raw = fs.readFileSync(getDataPath(), 'utf8').replace(/^\uFEFF/, '');
        return { raw: raw, data: JSON.parse(raw) };
    } catch (err) {
        return null;
    }
}

function fmt(value, digits) {
    const d = typeof digits === 'number' ? digits : 0;
    const n = Number(value || 0);
    return n.toLocaleString('zh-CN', { minimumFractionDigits: d, maximumFractionDigits: d });
}

function fmtCompact(value) {
    const n = Number(value || 0);
    if (n >= 1e9) return (n / 1e9).toFixed(2) + 'B';
    if (n >= 1e6) return (n / 1e6).toFixed(2) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(1) + 'K';
    return String(n);
}

function cstDateKey(date) {
    const t = new Date(date.getTime() + 8 * 3600 * 1000);
    return t.getUTCFullYear() + '-' +
        String(t.getUTCMonth() + 1).padStart(2, '0') + '-' +
        String(t.getUTCDate()).padStart(2, '0');
}

function emptyData(message) {
    return {
        meta: {
            version: 1,
            generated_at: '',
            start_date: '2026-09-05',
            end_date: '',
            active_days: 0,
            total_tokens: 0,
            total_requests: 0,
            total_cost_usd: 0,
            total_credits: 0,
            total_cost_cny: 0,
            agent_order: ['Trae', 'Codex', 'Claude', 'dsh'],
            agents: {},
            notes: [],
            last_error: message,
            last_attempt: ''
        },
        days: {}
    };
}

function buildHtml() {
    const tplPath = path.join(__dirname, 'media', 'template.html');
    let template;
    try {
        template = fs.readFileSync(tplPath, 'utf8');
    } catch (err) {
        log('读取模板失败：' + err.message);
        return '<!DOCTYPE html><html><body style="font-family:sans-serif;padding:24px;color:#ccc;background:#0d1117">' +
            '找不到看板模板：' + tplPath + '</body></html>';
    }

    const snapshot = readData();
    const json = snapshot ? snapshot.raw : JSON.stringify(emptyData('尚未生成数据，请点击右上角刷新按钮'));
    const safe = json
        .replace(/</g, '\\u003c')
        .replace(/\u2028/g, '\\u2028')
        .replace(/\u2029/g, '\\u2029');

    let html = template.replace('/*__DATA__*/', function () { return safe; });
    const csp = '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src data:; style-src \'unsafe-inline\'; font-src data:; script-src \'unsafe-inline\'; connect-src \'self\';">';
    html = html.replace('<meta charset="utf-8">', '<meta charset="utf-8">' + csp);
    return html;
}

function updateStatusBar() {
    if (!statusBarItem) {
        return;
    }
    const snapshot = readData();
    if (!snapshot) {
        statusBarItem.text = '$(graph) Token --';
        statusBarItem.tooltip = 'Token Tracker：尚未生成数据，点击查看';
        statusBarItem.command = 'tokenTracker.open';
        statusBarItem.show();
        return;
    }

    const meta = snapshot.data.meta || {};
    const days = snapshot.data.days || {};
    const today = days[cstDateKey(new Date())];
    const tokens = today ? Number(today.tokens || 0) : 0;
    const requests = today ? Number(today.requests || 0) : 0;
    const credits = today ? Number(today.credits || 0) : 0;

    statusBarItem.text = '$(graph) 今日 ' + fmtCompact(tokens) + ' token';
    const tooltip = new vscode.MarkdownString();
    tooltip.appendMarkdown('**Token Tracker**\n\n');
    tooltip.appendMarkdown('今日：' + fmt(tokens) + ' token · ' + fmt(requests) + ' 次请求\n\n');
    if (credits) {
        tooltip.appendMarkdown('今日 Trae：' + fmt(credits, 2) + ' 积分\n\n');
    }
    tooltip.appendMarkdown('累计：' + fmt(meta.total_tokens) + ' token · $' + Number(meta.total_cost_usd || 0).toFixed(2) + '\n\n');
    tooltip.appendMarkdown('更新于 ' + (meta.generated_at || '-'));
    statusBarItem.tooltip = tooltip;
    statusBarItem.command = 'tokenTracker.open';
    statusBarItem.show();
}

class DashboardViewProvider {
    resolveWebviewView(view) {
        this.view = view;
        view.webview.options = { enableScripts: true };
        view.webview.html = buildHtml();
        attachRefreshHandler(view.webview);
        view.onDidDispose(function () {
            if (this.view === view) {
                this.view = undefined;
            }
        }.bind(this));
        log('右侧栏视图已加载');
    }

    refresh() {
        if (this.view) {
            this.view.webview.html = buildHtml();
        }
    }

    pushData(raw) {
        if (!this.view) {
            return;
        }
        try {
            this.view.webview.postMessage({ type: 'data', raw: raw });
        } catch (err) { }
    }
}

// 数据文件变化后，直接把新数据推给已打开的看板，不重载页面
function pushData() {
    const snapshot = readData();
    if (!snapshot) {
        return;
    }
    if (provider) {
        provider.pushData(snapshot.raw);
    }
    if (panel) {
        try {
            panel.webview.postMessage({ type: 'data', raw: snapshot.raw });
        } catch (err) { }
    }
    updateStatusBar();
}

function refreshViews() {
    if (provider) {
        provider.refresh();
    }
    if (panel) {
        panel.webview.html = buildHtml();
    }
    updateStatusBar();
}

// 把界面里填的单价写进项目根的 prices.json，然后重算一次
function setModelPrice(msg) {
    return new Promise(function (resolve, reject) {
        const file = path.join(getRoot(), 'prices.json');
        let cfg = {};
        try {
            cfg = JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
        } catch (err) {
            cfg = {};
        }
        if (!cfg.models || typeof cfg.models !== 'object') {
            cfg.models = {};
        }
        const key = String(msg.model || '').trim();
        if (!key) {
            reject(new Error('缺少模型名'));
            return;
        }
        if (msg.remove) {
            delete cfg.models[key];
        } else {
            cfg.models[key] = {
                inp: Number(msg.inp) || 0,
                out: Number(msg.out) || 0,
                cr: Number(msg.cr) || 0,
                cc: Number(msg.cc) || 0
            };
        }
        try {
            fs.writeFileSync(file, JSON.stringify(cfg, null, 2), 'utf8');
        } catch (err) {
            reject(err);
            return;
        }
        log('已更新 prices.json：' + key);
        runCollector(false).then(function () {
            pushData();
            resolve();
        }, reject);
    });
}

function openPanel() {
    if (panel) {
        panel.reveal();
        panel.webview.html = buildHtml();
        return;
    }
    panel = vscode.window.createWebviewPanel(
        'tokenTrackerPanel',
        PANEL_TITLE,
        vscode.ViewColumn.One,
        { enableScripts: true, retainContextWhenHidden: true }
    );
    panel.webview.html = buildHtml();
    attachRefreshHandler(panel.webview);
    panel.onDidDispose(function () { panel = undefined; });
    log('已打开 Token 看板标签页');
}

function runCollector(withTrae05) {
    return new Promise(function (resolve, reject) {
        const root = getRoot();
        const script = path.join(root, 'run.ps1');
        if (!fs.existsSync(script)) {
            reject(new Error('未找到采集脚本：' + script));
            return;
        }
        let outputText = '';
        const args = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', script];
        if (withTrae05) {
            args.push('-RefreshTrae05');
        }
        const child = spawn('powershell.exe', args, {
            cwd: root,
            windowsHide: true
        });
        child.stdout.on('data', function (chunk) { outputText += chunk.toString(); });
        child.stderr.on('data', function (chunk) { outputText += chunk.toString(); });
        child.on('error', reject);
        child.on('close', function (code) {
            if (code === 0) {
                resolve();
            } else {
                const tail = outputText.trim().split(/\r?\n/).slice(-3).join(' ');
                reject(new Error(tail || ('采集脚本退出码 ' + code)));
            }
        });
    });
}

async function refreshData() {
    if (collecting) {
        vscode.window.setStatusBarMessage('Token Tracker：正在采集，请稍候', 3000);
        return;
    }
    collecting = true;
    log('开始刷新数据');
    try {
        await vscode.window.withProgress({
            location: vscode.ProgressLocation.Notification,
            title: 'Token Tracker：正在汇总 token 用量'
        }, function () {
            return runCollector(true);
        });
    } finally {
        collecting = false;
    }
    refreshViews();
    log('数据刷新完成');
    vscode.window.setStatusBarMessage('Token Tracker：数据已刷新', 4000);
}

function attachRefreshHandler(webview) {
    webview.onDidReceiveMessage(function (msg) {
        if (!msg) {
            return;
        }
        if (msg.type === 'setPrice') {
            setModelPrice(msg).then(function () {
                try {
                    webview.postMessage({ type: 'price-saved' });
                } catch (e) { }
            }, function (err) {
                log('改价失败：' + err.message);
                try {
                    webview.postMessage({ type: 'price-error', message: err.message });
                } catch (e) { }
            });
            return;
        }
        if (msg.type !== 'refresh') {
            return;
        }
        refreshData().catch(function (err) {
            log('刷新失败：' + err.message);
            try {
                webview.postMessage({ type: 'refresh-error', message: err.message });
            } catch (e) { }
        });
    });
}

function startWatching(context) {
    const dataPath = getDataPath();
    fs.watchFile(dataPath, { interval: 2000 }, function (current, previous) {
        if (current.mtimeMs !== previous.mtimeMs || current.size !== previous.size) {
            if (watchTimer) {
                clearTimeout(watchTimer);
            }
            watchTimer = setTimeout(pushData, 400);
        }
    });
    context.subscriptions.push({
        dispose: function () {
            if (watchTimer) {
                clearTimeout(watchTimer);
            }
            fs.unwatchFile(dataPath);
        }
    });
}

// 后台增量采集：日志解析带文件级缓存，跑一次约 1 秒，不需要手动刷新
function startAutoCollect(context) {
    const timer = setInterval(function () {
        if (collecting) {
            return;
        }
        collecting = true;
        runCollector(false).then(function () {
            collecting = false;
            pushData();
        }, function (err) {
            collecting = false;
            log('自动采集失败：' + err.message);
        });
    }, 120000);
    context.subscriptions.push({ dispose: function () { clearInterval(timer); } });
}

function activate(context) {
    output = vscode.window.createOutputChannel('Token Tracker');
    context.subscriptions.push(output);
    log('扩展已激活');

    statusBarItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 99);
    statusBarItem.command = 'tokenTracker.open';
    statusBarItem.show();
    context.subscriptions.push(statusBarItem);

    provider = new DashboardViewProvider();
    context.subscriptions.push(vscode.window.registerWebviewViewProvider(VIEW_ID, provider, {
        webviewOptions: { retainContextWhenHidden: true }
    }));

    context.subscriptions.push(vscode.commands.registerCommand('tokenTracker.open', openPanel));
    context.subscriptions.push(vscode.commands.registerCommand('tokenTracker.openSidebar', async function () {
        try {
            await vscode.commands.executeCommand('workbench.view.extension.tokenTrackerContainer');
        } catch (err) {
            log('打开右侧栏失败：' + err.message);
        }
        try {
            await vscode.commands.executeCommand('tokenTrackerView.focus');
        } catch (err) {
            log('聚焦视图失败：' + err.message);
        }
    }));
    context.subscriptions.push(vscode.commands.registerCommand('tokenTracker.refresh', async function () {
        try {
            await refreshData();
        } catch (err) {
            log('刷新失败：' + err.message);
            vscode.window.showErrorMessage('Token Tracker 刷新失败：' + err.message);
        }
    }));

    updateStatusBar();
    startWatching(context);
    startAutoCollect(context);
}

function deactivate() {
    if (watchTimer) {
        clearTimeout(watchTimer);
    }
}

module.exports = { activate: activate, deactivate: deactivate };
