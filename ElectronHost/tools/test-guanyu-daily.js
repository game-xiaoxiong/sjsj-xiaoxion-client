'use strict';

// node tools/test-guanyu-daily.js
// Compile the production AS3 classes into an isolated SWF11 fixture and run it
// with the application's Flash plugin. No accounts or live game requests.
if (!process.versions.electron) {
  const fs = require('fs');
  const os = require('os');
  const path = require('path');
  const { spawnSync } = require('child_process');
  const sdk = process.env.FLEX_SDK || path.join(process.env.USERPROFILE, 'SDKs', 'flex416');
  const player = process.env.PLAYERGLOBAL_SWC || path.join(process.env.USERPROFILE, 'SDKs', 'playerglobal32_0.swc');
  const java = process.env.MYT_JAVA || 'D:\\path\\jre8\\bin\\java.exe';
  const outputDir = path.join(os.tmpdir(), 'opencode', 'guanyu-daily-fixture');
  fs.mkdirSync(outputDir, { recursive: true });
  const output = path.join(outputDir, 'fixture.swf');
  const build = spawnSync(java, [
    '-Dflexlib=' + path.join(sdk, 'frameworks'), '-jar', path.join(sdk, 'lib', 'mxmlc.jar'),
    '-load-config=', '-external-library-path+=' + player, '-swf-version=11', '-debug=false',
    '-source-path+=' + path.join(__dirname, '..', 'src', 'hook'), '-source-path+=' + path.join(__dirname, '..', 'src', 'util'), '-output=' + output,
    path.join(__dirname, 'fixtures', 'GuanYuDailyFixture.as')
  ], { encoding: 'utf8', timeout: 60000 });
  if (build.stdout) process.stdout.write(build.stdout);
  if (build.stderr) process.stderr.write(build.stderr);
  if (build.error || build.status !== 0) throw build.error || new Error('Fixture compilation failed');
  const env = Object.assign({}, process.env);
  delete env.ELECTRON_RUN_AS_NODE;
  const run = spawnSync(require('electron'), [__filename, '--fixture-swf', output],
    { encoding: 'utf8', timeout: 30000, env });
  if (run.stdout) process.stdout.write(run.stdout);
  if (run.stderr) process.stderr.write(run.stderr);
  if (run.error) throw run.error;
  process.exit(run.status === 0 ? 0 : 1);
} else {
  const { app, BrowserWindow } = require('electron');
  const fs = require('fs');
  const http = require('http');
  const assert = require('assert');
  const flash = require('../src/flash');
  const plugin = flash.resolveFlashPath();
  if (!plugin) throw new Error('Flash plugin not found');
  app.commandLine.appendSwitch('ppapi-flash-path', plugin);
  app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));
  const swf = process.argv[process.argv.indexOf('--fixture-swf') + 1];
  let server;
  let window;
  app.whenReady().then(async () => {
    server = http.createServer((request, response) => {
      if (request.url === '/fixture.swf') {
        response.writeHead(200, { 'content-type': 'application/x-shockwave-flash' });
        response.end(fs.readFileSync(swf));
      } else {
        response.writeHead(200, { 'content-type': 'text/html' });
        response.end('<html><body><script>window.result=null;function reportGuanYuFixture(r){window.result=r;}</script>'
          + '<embed src="/fixture.swf" type="application/x-shockwave-flash" width="100" height="100" allowScriptAccess="always"></body></html>');
      }
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    window = new BrowserWindow({ show: false, webPreferences: { plugins: true, backgroundThrottling: false, contextIsolation: false } });
    await window.loadURL('http://127.0.0.1:' + server.address().port + '/');
    for (let i = 0; i < 80; i++) {
      const result = await window.webContents.executeJavaScript('window.result');
      if (result) {
        for (const name of result.checks || []) console.log('PASS ' + name);
        assert(result.ok, result.error || 'Fixture failed');
        console.log('ALL PASS (' + result.passed + ') in Flash / SWF11');
        window.destroy(); server.close(); app.exit(0);
        return;
      }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error('Flash fixture timed out');
  }).catch(error => {
    console.error(error.stack || error);
    if (window && !window.isDestroyed()) window.destroy();
    if (server) server.close();
    app.exit(1);
  });
}
