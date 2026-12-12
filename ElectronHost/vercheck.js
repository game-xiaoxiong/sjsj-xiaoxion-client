const { app } = require('electron');

console.log('CHROME=' + process.versions.chrome);
console.log('NODE=' + process.versions.node);
console.log('ELECTRON=' + process.versions.electron);
console.log('ARCH=' + process.arch);
console.log('UA_TEST skipped (no window)');

app.whenReady().then(() => {
  console.log('READY_OK');
  app.quit();
});
