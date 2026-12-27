/**
 * KisakiGals Locale Emulator 转区启动插件入口（v2.0.0 · 开箱即用版）
 * 上游项目：https://github.com/xupefei/Locale-Emulator (LGPL-3.0)
 */
module.exports = {
  id: 'locale-emulator',

  onInit(ctx) {
    const profile = String(ctx.config.locale_profile || 'ja-JP').trim();
    const customPath = String(ctx.config.le_path || '').trim();
    const fallback = ctx.config.fallback_normal !== false;
    ctx.log(
      `locale-emulator v2.0.0 initialized (profile=${profile}, runtime=${customPath || 'bundled'}, fallback_normal=${fallback})`
    );
  },

  onGameLaunch(ctx, payload) {
    const profile = String(ctx.config.locale_profile || 'ja-JP').trim();
    const gameId = payload && payload.gameId != null ? payload.gameId : '?';
    ctx.log(`onGameLaunch gameId=${gameId}, profile=${profile}`);
  },

  onDispose() {
    // 无额外系统句柄需要释放
  }
};
