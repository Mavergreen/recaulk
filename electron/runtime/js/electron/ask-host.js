'use strict';
// spec: electron/runtime/host/EHAcceptor.h -- what the app is about to do, which the host may refuse. The app gets the refusal as an
//       error, and so it does when there is no answer: then nobody has allowed it.
function askHost(channel, method, payload) {
  const answer = channel.callSync(method, payload);
  if (!answer) throw new Error(`${method}: there is no answer, so it was not done`);
  if (answer.refused !== undefined) throw new Error(answer.refused);
  return answer;
}

module.exports = { askHost };
