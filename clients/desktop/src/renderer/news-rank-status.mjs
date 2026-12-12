import {t} from './locale.mjs'
/**
 * What the news page says when no model can rank new articles, from the runtime's reason code `rank_error`
 * (runtime/src/news/ranking.ts newsRankFailure). Which model ranks is not the user's concern, so only this is shown.
 * Null while ranking works.
 */
export function newsRankNotice(news){
 switch(news?.rank_error){
  case undefined:case null:case '':return null
  case 'key_rejected':return t('新文章暂时没法按你的兴趣排序：打分模型的密钥已失效或被拒绝，换好后会自动恢复。')
  case 'quota_exhausted':return t('新文章暂时没法按你的兴趣排序：打分模型的额度不足，充值后会自动恢复。')
  case 'rate_limited':return t('新文章暂时没法按你的兴趣排序：打分模型的请求太频繁，稍后会自动重试。')
  case 'not_configured':return t('新文章暂时没法按你的兴趣排序：还没有可用的打分模型。')
  case 'invalid_response':return t('新文章暂时没法按你的兴趣排序：打分模型的回答没法用，稍后会自动重试。')
  default:return t('新文章暂时没法按你的兴趣排序：打分模型暂时连不上，稍后会自动重试。')
 }
}
