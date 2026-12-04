#!/usr/bin/env node
// Starts a throwaway relay for client integration tests: in-memory stores,
// open chain-Space creation, prints its URL. Usage: node serve-dev.mjs <compiled server.js> [port]
import {pathToFileURL} from 'node:url';
const [serverPath, port = '0'] = process.argv.slice(2);
const {RelayServer} = await import(pathToFileURL(serverPath).href);
const service = new RelayServer({securityPath: ':memory:', spaceLogPath: ':memory:', bootstrapToken: 'dev-only-bootstrap-token-not-secret', openSpaceCreation: true, requestsPerMinute: 100000, bootstrapPerMinute: 100000, globalRequestsPerMinute: 1000000, globalBootstrapPerMinute: 1000000, port: Number(port), bind: '127.0.0.1'});
const url = await service.listen();
console.log(url);
process.on('SIGTERM', async () => {await service.close(); process.exit(0);});
