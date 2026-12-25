// stderr: electron: a reply came after callSync had returned, and was dropped
receiver.reply = () => check(false, 'the late reply arrived');
receiver.event = (name) => { if (name === 'after it') end(); };
start();
const error = thrown(() => host.callSync('late'));
same(error.code, 'EH_LATE_REPLY');
check(error.message.includes('late'), 'the method in the message');
host.post('emit', [['after it']]);
