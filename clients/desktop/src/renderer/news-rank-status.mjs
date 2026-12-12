import {t} from './locale.mjs'
/**
 * What the news page says about ranking, from the runtime's reason codes (runtime/src/news/ranking.ts newsRankFailure):
 * `rank_error` means nothing ranks and the page falls back to newest first; `rank_fallback` means the chat model ranks
 * because the dedicated ranker failed. Null when ranking works normally.
 */
export function newsRankNotice(news){
 if(news?.rank_error)switch(news.rank_error){
  case 'key_rejected':return t('推荐排序暂不可用：资讯评分密钥已失效或被拒绝。先按时间展示，换好密钥后会自动恢复。')
  case 'quota_exhausted':return t('推荐排序暂不可用：资讯评分额度不足。先按时间展示，充值后会自动恢复。')
  case 'rate_limited':return t('推荐排序暂不可用：资讯评分请求过于频繁。先按时间展示，稍后会自动重试。')
  case 'invalid_response':return t('推荐排序暂不可用：评分模型的回答无法使用。先按时间展示，稍后会自动重试。')
  case 'not_configured':return t('推荐排序暂不可用：没有可用的资讯评分模型。先按时间展示。')
  default:return t('推荐排序暂不可用：资讯评分服务暂时连不上。先按时间展示，稍后会自动重试。')
 }
 if(news?.rank_fallback)switch(news.rank_fallback){
  case 'key_rejected':return t('资讯评分密钥已失效或被拒绝，暂时改用对话模型判断相关度。')
  case 'quota_exhausted':return t('资讯评分额度不足，暂时改用对话模型判断相关度。')
  default:return t('资讯评分服务暂时不可用，暂时改用对话模型判断相关度。')
 }
 return null
}
