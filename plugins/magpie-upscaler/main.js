/**
 * KisakiGals Magpie 无头超分插件入口（v1.0.0）
 * 上游内核：https://github.com/Blinue/Magpie (Magpie.Core, GPL-3.0)
 */
module.exports = {
  id: 'magpie-upscaler',

  onInit(ctx) {
    const preset = String(ctx.config.default_preset || 'gal_high');
    const hotkey = String(ctx.config.hotkey || 'Win+Alt+A');
    ctx.log(`magpie-upscaler v1.0.0 initialized (preset=${preset}, hotkey=${hotkey})`);
  },

  onGameLaunch(ctx, payload) {
    const gameId = payload && payload.gameId != null ? payload.gameId : '?';
    ctx.log(`magpie-upscaler tracking gameId=${gameId}`);
  },

  onDispose() {
    // 宿主 MagpieUpscalerService 负责优雅停止无头进程
  }
};
