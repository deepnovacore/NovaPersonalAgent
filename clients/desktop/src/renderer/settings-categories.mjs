import {t} from './locale.mjs'
// The panel's page-level navigation, kept DOM-free so the category table and
// its keyboard mapping stay unit-testable. Category membership lives here and
// never as markup attributes: the section tags themselves carry contract-pinned
// text that additive attributes would disturb.
// The rail follows the phone app's four headings (模型 · 能力 · 设备与空间 · 通用).
// Every category keeps its id, so deep links, focusCategory pushes and stored
// selections survive the regrouping; only order and headings changed.
export const SETTINGS_GROUPS = Object.freeze([
  Object.freeze({id: 'model', get label() { return t('模型') }}),
  Object.freeze({id: 'capability', get label() { return t('能力') }}),
  Object.freeze({id: 'space', get label() { return t('设备与空间') }}),
  Object.freeze({id: 'general', get label() { return t('通用') }}),
])

export const SETTINGS_CATEGORIES = Object.freeze([
  // Shown only when this build ships experience Spaces (see react/settings.tsx); first in its group.
  Object.freeze({id: 'experience', group: 'model', get label() { return t('体验码') }, sections: Object.freeze([])}),
  Object.freeze({id: 'secrets', group: 'model', get label() { return t("API 密钥") }, sections: Object.freeze(['chatgpt-settings','secrets'])}),
  Object.freeze({id: 'models', group: 'model', get label() { return t("模型") }, sections: Object.freeze(['models-section','pipeline'])}),
  Object.freeze({id: 'usage', group: 'model', get label() { return t("用量") }, sections: Object.freeze(['frontend-usage-section'])}),
  Object.freeze({id: 'connectors', group: 'capability', get label() { return t("连接器") }, sections: Object.freeze(['im-section','connections-section'])}),
  Object.freeze({id: 'skills', group: 'capability', get label() { return t('技能') }, sections: Object.freeze(['skills-section'])}),
  // 执行器 owns the vision and coding sub-tabs; the coding page keeps the executor
  // configuration and workspace cards, so both sections belong to this category.
  Object.freeze({id: 'capabilities', group: 'capability', get label() { return t("执行器") }, sections: Object.freeze(['capabilities-section','codex-projects'])}),
  Object.freeze({id: 'mcp', group: 'capability', get label() { return t("MCP") }, sections: Object.freeze(['mcp-section'])}),
  Object.freeze({id: 'knowledge', group: 'capability', get label() { return t("知识库") }, sections: Object.freeze(['knowledge-section'])}),
  Object.freeze({id: 'permissions', group: 'capability', get label() { return t("权限") }, sections: Object.freeze(['desktop-permissions-section','codex-approval-section'])}),
  // The unified Space's members, drawn by react/settings/devices.tsx (board C).
  Object.freeze({id: 'devices', group: 'space', get label() { return t("设备") }, sections: Object.freeze([])}),
  Object.freeze({id: 'general', group: 'general', get label() { return t("通用") }, sections: Object.freeze([
    'language-section', 'startup-view-section', 'wake-word-section', 'notifications-section',
    'intent-section', 'proactivity-section', 'display-section',
  ])}),
  // Visor and orb skins, unchanged; the id stays 'themes' for existing deep links.
  Object.freeze({id: 'themes', group: 'general', get label() { return t("外观") }, sections: Object.freeze(['visor-section','orb-skin-section'])}),
  Object.freeze({id: 'diary', group: 'general', get label() { return t('简报') }, sections: Object.freeze(['diary-section'])}),
  Object.freeze({id: 'privacy', group: 'general', get label() { return t("隐私与数据") }, sections: Object.freeze(['privacy-section'])}),
])

/** The visible categories under their headings, in rail order; empty groups are dropped. */
export function groupedCategories(categories = SETTINGS_CATEGORIES) {
  return SETTINGS_GROUPS
    .map(group => ({group, categories: categories.filter(category => category.group === group.id)}))
    .filter(entry => entry.categories.length > 0)
}

/** The settings window is titled after the page on screen, like the macOS settings app. */
export function categoryTitle(id) {
  return SETTINGS_CATEGORIES.find(category => category.id === resolveCategory(id))?.label ?? t('设置')
}

const LAST_CATEGORY_KEY = 'nova:settings:last-category'

function storageOrNull(storage) {
  try { return storage ?? globalThis.window?.localStorage ?? globalThis.localStorage ?? null } catch { return null }
}

/** The page the window was last left on; a private or full store simply falls back to 通用. */
export function readLastCategory(storage) {
  try {
    const id = storageOrNull(storage)?.getItem(LAST_CATEGORY_KEY)
    return typeof id === 'string' && isValidCategory(id) ? resolveCategory(id) : null
  } catch { return null }
}

export function writeLastCategory(id, storage) {
  try { if (isValidCategory(id)) storageOrNull(storage)?.setItem(LAST_CATEGORY_KEY, resolveCategory(id)) } catch { /* convenience only */ }
}

/** Old deep links keep working after the settings categories were split. */
const CATEGORY_ALIASES = Object.freeze({
  im: 'connectors',
  connections: 'connectors',
  pipeline: 'models',
  'local-models': 'models',
  codex: 'capabilities',
})

export function categoryIds() {
  return SETTINGS_CATEGORIES.map(category => category.id)
}

export function resolveCategory(id) {
  return CATEGORY_ALIASES[id] ?? id
}

export function isValidCategory(id) {
  return categoryIds().includes(resolveCategory(id))
}

/** Every section owned by any category, so a caller can hide the panel in one pass. */
export function categorySectionIds() {
  return SETTINGS_CATEGORIES.flatMap(category => category.sections)
}

/**
 * Roving-focus mapping for the vertical sidebar. Deliberately separate from
 * the removed channel-tabs board, which was horizontal and fixed at
 * two tabs; null means the key is not a navigation key and must pass through.
 */
export function categoryTabForKey(activeCategory, key, ids = categoryIds()) {
  if (key === 'Home') return ids[0]
  if (key === 'End') return ids[ids.length - 1]
  const current = ids.indexOf(activeCategory)
  if (current === -1) return null
  if (key === 'ArrowUp' || key === 'ArrowLeft') return ids[(current + ids.length - 1) % ids.length]
  if (key === 'ArrowDown' || key === 'ArrowRight') return ids[(current + 1) % ids.length]
  return null
}
