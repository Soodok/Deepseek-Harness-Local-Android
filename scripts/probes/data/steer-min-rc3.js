// 夹具：@deepseek-ai/dsh-client-ui-conversation@0.2.2-rc.3 的 lib/client.js
// 中两段**原文**（rolldown 压缩形态，26 行 / 685 KB 的那个文件）。
// 只取了 steerQueue 与 updateQueue，外面包一层最小可解析的类壳，
// 让它能过 node --check —— 补丁器是文本级替换，不需要整份 bundle。
//
// 为什么必须有这份夹具：2026-11-30 runtime-build 连续三次红在 Step 5，
// 原因就是补丁器只认「未压缩」锚点（带空格、双引号），而 npm 发布版从
// rc.3 起是压缩形态（无空格、反引号）。只测 zip 里那份旧的未压缩产物，
// 探针会全年恒绿，CI 却一直红。
class Fixture {
  async updateQueue(itemId,action){const result=await this.scopedSession(`updateQueue`).updateQueue(itemId,action);if(!result.ok){if(action.kind===`steer`&&(result.error.code===`session/steer-unavailable`||result.error.code===`session/queue-item-not-found`))return;throw new Error(`conversation.updateQueue failed: ${result.error.code}: ${result.error.message}`)}}
  async steerQueue(session,shell){const queued=session.projections.faceOf(`inbox`).getSnapshot()?.[`next-turn`]??[];if(queued.length===0)return;for(const item of queued){const result=await session.updateQueue(item.id,{kind:`steer`});if(result.ok)continue;if(result.error.code===`session/steer-unavailable`||result.error.code===`session/queue-item-not-found`)return;shell.notify(`error`,this.t(`queue.steerFailed`));return}}
}
export { Fixture };
