// Classic worker for the worker socket fixture: a WebSocket and a POST, both of which must be stopped.
const ws = new WebSocket('ws://' + location.host + '/ws/classic');
ws.onerror = () => postMessage('socket-error');
fetch('/api/worker-post', { method: 'POST', body: 'w' }).catch(() => {});
