// Module worker for the worker socket fixture.
import { dep } from './worker-dep.mjs';
const ws = new WebSocket('ws://' + location.host + '/ws/module');
ws.onerror = () => postMessage('socket-error:' + dep.readyState);
