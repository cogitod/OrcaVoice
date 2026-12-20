process.env.BOTIUM_ANALYTICS = 'false'
const { spawnSync } = require('node:child_process')
const { readFileSync } = require('node:fs')
const { EventEmitter } = require('node:events')
const { BotDriver, ScriptingConstants: C } = require('botium-core')

async function run() {
  const driver = new BotDriver({ SCRIPTING_MATCHING_MODE: 'equals' })
  const compiler = driver.BuildCompiler()
  const [convo] = compiler.Compile(
    readFileSync(`${__dirname}/voice.convo.txt`),
    C.SCRIPTING_FORMAT_TXT,
    C.SCRIPTING_TYPE_CONVO
  )
  const turns = convo.conversation.filter((step) => step.sender === 'me')
  if (!turns.length) {
    throw new Error('Empty transcript')
  }
  const result = spawnSync(
    process.argv[2],
    [
      process.argv[3],
      '-voiceWake',
      'YES',
      '-voiceShortReplies',
      'YES',
      '-voiceStyle',
      'Chat',
      '-voiceArchive',
      'YES'
    ],
    {
      input: turns.map((step) => `${step.messageText}\n`).join(''),
      encoding: 'utf8',
      timeout: 30000
    }
  )
  if (result.error) {
    throw result.error
  }
  if (result.status !== 0) {
    throw new Error(result.stderr || result.signal)
  }
  const replies = result.stdout.trimEnd().split('\n')
  if (replies.length !== turns.length) {
    throw new Error(result.stdout)
  }
  let index = 0
  await convo.Run({
    caps: driver.caps,
    eventEmitter: new EventEmitter(),
    UserSays({ messageText }) {
      if (messageText !== turns[index].messageText) {
        throw new Error('Transcript diverged')
      }
      console.log(messageText, '->', replies[index])
    },
    WaitBotSays() {
      return { messageText: replies[index++] }
    }
  })
  if (index !== turns.length) {
    throw new Error('Missing assertion')
  }
  console.log('PASS', convo.header.name, index, 'turns')
}
run().catch((error) => {
  console.error(error.message)
  process.exitCode = 1
})
