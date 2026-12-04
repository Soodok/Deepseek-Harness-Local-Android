// 夹具：@deepseek-ai/dsh-api-session-controller@0.2.2-rc.3 的 lib/index.js 中
// steer 守卫那一段**原文**（未压缩，带 tab 缩进）。外面包一层最小壳让它可解析。
// 与 zip 里的 0.2.1-rc.2 形态一致 —— 这一处上游没改过压缩，两版都是 pretty。
class RemoteError extends Error {
  constructor(code, message, extra) { super(message); this.code = code; Object.assign(this, extra); }
}
class Shell {
  handle(request, located, agent) {
    const { target, message } = located;
    if (request.action.kind === "steer" && (target !== "next-turn" || agent.status !== "running")) throw new RemoteError("session/steer-unavailable", "current turn no longer accepts steering", { itemId: request.itemId });
    return { target, message };
  }
}
export { Shell };
