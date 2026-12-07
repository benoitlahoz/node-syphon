// Starts the directory, prints the pid of its process, and waits.
const { SyphonServerDirectory } = require('../..');

const directory = new SyphonServerDirectory();
directory.listen();
console.log(`pid ${directory.debug.pid}`);
setInterval(() => {}, 1000);
