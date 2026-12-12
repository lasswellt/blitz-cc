// Dependency of the module worker: it runs before the importing module's own code.
export const dep = new WebSocket('ws://' + location.host + '/ws/module-dep');
