globalThis.log.push('await');
await new Promise((resolve) => setTimeout(resolve, 100));
globalThis.log.push('awaited');
