const embedBreathe = process.env.ORCA_EMBED_BREATHE === '1'
const directory = `native/voice-macos/.build/${embedBreathe ? 'embedded' : 'public'}`
const memoryResources = ['orca-breathe.node', 'orca-breathe.cjs']
const voiceResources = ['Orca Voice.app', ...(embedBreathe ? memoryResources : [])].map((to) => ({
  from: `${directory}/${to}`,
  to
}))

module.exports = { embedBreathe, memoryResources, voiceResources }
