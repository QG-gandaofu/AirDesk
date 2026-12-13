// Test-only: the listener binds to an ephemeral IPv4 loopback port.
const aedes = require('../.cache/mqtt-lab/node_modules/aedes')();
const net = require('node:net');
const server = net.createServer(aedes.handle);
aedes.authenticate = (client, user, pass, cb) =>
  cb(null, ['desk', 'node'].includes(user) && pass?.toString() === 'local-test');
aedes.on('subscribe', (items, client) => {
  if (client?.id.startsWith('desk-') && items.some(x => x.topic === 'airdesk/+/state'))
    console.log('ready');
});
aedes.on('publish', packet => {
  if(packet.topic === 'airdesk/DEAD42EF/status' && packet.retain) console.log(packet.payload.toString());
});
server.listen(0,'127.0.0.1',()=>console.log('port ' + server.address().port));
process.stdin.on('data',()=>{server.close();aedes.close(()=>process.exit(0));});
setTimeout(()=>process.exit(2),30000).unref();
