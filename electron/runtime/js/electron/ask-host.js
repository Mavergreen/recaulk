'use strict';
// spec: electron/runtime/host/EHAcceptor.h -- what the app is about to do, which the host may refuse. The app gets the refusal as an
//       error, and so it does when there is no answer: then nobody has allowed it.
const { isText, whatIs } = require('./carry');

function askHost(channel, method, payload) {
  const answer = channel.callSync(method, payload);
  if (!answer) throw new Error(`${method}: there is no answer, so it was not done`);
  if (answer.refused !== undefined) throw new Error(answer.refused);
  return answer;
}

// Before the app uses something. what: which of EHAcceptor's questions (EHApp.m answerToUse:). given: texts, or undefined; any
// other value is only told of, by its name.
function askUse(channel, what, given = {}) {
  const uncarried = {};
  for (const [name, value] of Object.entries(given)) if (value !== undefined && !isText(value)) uncarried[name] = whatIs(value);
  const said = Object.fromEntries(Object.entries(given).filter(([name]) => !Object.hasOwn(uncarried, name)));
  return askHost(channel, 'app.accept', { what, ...said, uncarried });
}

module.exports = { askHost, askUse };
