import {fetchKnowledgeUrl} from '../knowledge/documents.js'
/** The article page as text, read with the knowledge reader's public-address, redirect and size limits. */
export async function readArticleText(url:string,signal:AbortSignal):Promise<string>{return (await fetchKnowledgeUrl(url,signal)).text}
/**
 * The opening of an article from its page text: what follows the headline. Pages name it first in their <title>, before
 * the navigation, so the text after the second mention (the heading above the body) is taken. Null without one, or when
 * too little is left.
 */
export function articleExcerpt(text:string,title:string,limit=1200):string|null{
 const flat=text.replace(/\s+/gu,' ').trim(),full=title.replace(/\s+/gu,' ').trim(),head=full.slice(0,24).trim()
 if(head.length<4)return null
 const first=flat.indexOf(head),second=first>=0?flat.indexOf(head,first+head.length):-1
 // Pages name the article in their <title> first; the body follows its heading, the second mention. With only one, the
 // page may be a consent wall or an index around the <title>: nothing to judge by.
 if(second<0)return null
 const after=flat.slice(second)
 // Text that only repeats the headline is no body either.
 const rest=(after.startsWith(full)?after.slice(full.length):after.slice(head.length)).trim().slice(0,limit)
 return rest.length>=120?rest:null
}
