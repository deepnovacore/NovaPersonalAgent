import '../../context/display_contract.dart' show profileEntryKey;
import '../../context/profile_entries.dart';
import '../../memory/local_memory_store.dart';
import '../../photos/photo_index.dart' show PhotoCount;
import '../../persona/user_name.dart' show addressUser;
import '../profile_tags.dart' show profileInterestItems, profileKeywordItems;

/// The one thing the user can do to let the profile move on again.
enum ProfileAction { authorize, model, connectors, settings }

/// Who wrote what the profile shows.
enum ProfileAuthor { you, nova }

/// Coordinator codes that only the user can clear, and the one action for
/// each. Every other code is retried by the system and never shown.
const profileActionCodes = {
  'processing_not_allowed': ProfileAction.authorize,
  'processing_consent_required': ProfileAction.authorize,
  'model_required': ProfileAction.model,
  'provider_changed': ProfileAction.model,
  'connector_unavailable': ProfileAction.connectors,
  'source_expired': ProfileAction.connectors,
  'authorization_changed': ProfileAction.connectors,
  'profile_checkpoint_storage_full': ProfileAction.settings,
};

/// Memory kinds in the order the page groups them, with their headings.
/// A kind the Host adds later falls under the last group.
const profileMemoryKinds = [
  ('preference', '偏好', 'Preferences'),
  ('fact', '事实', 'Facts'),
  ('plan', '计划', 'Plans'),
  ('goal', '目标', 'Goals'),
  ('commitment', '答应的事', 'Commitments'),
  ('concern', '在意的事', 'Concerns'),
  ('todo', '待办', 'To-dos'),
  ('idea', '想法', 'Ideas'),
  ('topic', '话题', 'Topics'),
  ('entity', '人和事', 'People and things'),
  ('profile', '关于你', 'About you'),
];

/// The group a memory kind is shown under.
String profileMemoryGroup(String? kind) =>
    profileMemoryKinds.any((group) => group.$1 == kind)
    ? kind!
    : profileMemoryKinds.last.$1;

/// One thing the page can show and open: the introduction, the work
/// section, an interest, a keyword or a memory.
class ProfileItem {
  const ProfileItem({
    required this.section,
    required this.title,
    required this.text,
    this.names = const [],
    this.refs = const [],
    this.memoryId,
    this.kind,
    this.addedAt,
    this.quote,
    this.author = ProfileAuthor.nova,
    this.ids = const [],
    this.version,
    this.editable = true,
  });

  /// `about`, `work`, `interests`, `keywords` or `memory`.
  final String section;
  final String title, text;

  /// The stored names this item stands for, which forgetting suppresses
  /// (several for the work section, the about text for the introduction).
  final List<String> names;

  /// Durable evidence ids (local mode only).
  final List<String> refs;
  final String? memoryId, kind, addedAt, quote;
  final ProfileAuthor author;

  /// The Host's entry ids this item stands for (Space mode), for its sources.
  final List<String> ids;

  /// A Host memory's version, the base for forgetting it (Space mode).
  final Object? version;

  /// False for a memory the Host will not let anyone change.
  final bool editable;

  /// Stable within one profile: what the page hides while a forget waits.
  String get key => memoryId != null
      ? 'memory:$memoryId'
      : '$section:${names.map(profileEntryKey).join('|')}';
}

/// 「照片里的你」: what the photos tagged on this phone show, and how far
/// tagging got. Labels and places only; the photos never leave the phone.
class ProfilePhotos {
  const ProfilePhotos({
    this.labels = const [],
    this.places = const [],
    this.people = 0,
    this.pets = 0,
    this.seen = 0,
    this.total = 0,
    this.indexing = false,
    this.limited = false,
  });

  /// Display labels and place names, most frequent first.
  final List<PhotoCount> labels, places;

  /// Photos showing people, and pets.
  final int people, pets;

  /// Photos tagged so far, and in the window.
  final int seen, total;
  final bool indexing;

  /// Only the photos the user picked in iOS are visible.
  final bool limited;

  bool get hasContent =>
      labels.isNotEmpty || places.isNotEmpty || people > 0 || pets > 0;
  bool get isEmpty => !hasContent && !indexing;
}

/// What the profile page shows, built the same way for both modes.
class ProfileView {
  const ProfileView({
    this.about,
    this.coreTags = const [],
    this.workItems = const [],
    this.interests = const [],
    this.keywords = const [],
    this.memory = const [],
    this.organizing = false,
    this.running = false,
    this.action,
    this.local = false,
    this.canSeeSources = false,
    this.canForget = false,
    this.canEditAbout = false,
    this.canForgetMemory = false,
    this.remark,
    this.photos,
  });

  /// What the photos show; null where this phone does not tag them.
  final ProfilePhotos? photos;

  /// The introduction; what the user wrote wins over what NearSide drafted.
  final ProfileItem? about;

  /// The three newest keywords that are not already an interest.
  final List<ProfileItem> coreTags;

  /// Each work item on its own, so one can be opened and forgotten alone.
  final List<ProfileItem> workItems;

  /// The work section as one card: every item on its own line.
  ProfileItem? get work => workItems.isEmpty
      ? null
      : ProfileItem(
          section: 'work',
          title: '工作',
          text: [for (final item in workItems) workLine(item)].join('\n'),
          names: [for (final item in workItems) ...item.names],
          ids: [for (final item in workItems) ...item.ids],
          refs: {for (final item in workItems) ...item.refs}.toList(),
          addedAt: workItems.first.addedAt,
        );

  /// One work item as the card shows it: "title：text" (": " in English).
  /// Without [english], the item's own script decides: a full-width colon
  /// only when it has Chinese in it.
  static String workLine(ProfileItem item, {bool? english}) {
    final title = item.title.trim(), text = item.text.trim();
    if (title.isEmpty) return text;
    final latin = english ?? !_cjk.hasMatch('$title$text');
    return text.isEmpty ? title : '$title${latin ? ': ' : '：'}$text';
  }

  static final _cjk = RegExp(r'[\u3400-\u9fff]');

  /// Every interest, newest first; the page shows the first [shownInterests].
  final List<ProfileItem> interests;

  /// Every keyword, newest first (exported; the page shows [coreTags]).
  final List<ProfileItem> keywords;

  /// Remembered entries, newest first.
  final List<ProfileItem> memory;

  /// Nothing to show yet, but NearSide is reading: sections fill in place.
  final bool organizing;

  /// A round is writing right now, whatever is already shown: sections it
  /// has not reached yet wait as skeletons and what it adds fades in.
  final bool running;

  /// Missing sections wait as skeletons and new items fade in.
  bool get fillingIn => organizing || running;

  /// Set only when the user has to act for the profile to move on.
  final ProfileAction? action;

  /// The device's own profile, not a paired Host's.
  final bool local;

  /// What this device can do here; a paired phone gets what its Host
  /// advertises, and a button it cannot use is never drawn.
  final bool canSeeSources, canForget, canEditAbout, canForgetMemory;

  /// The persona's one line about the user; display only, never a fact.
  final String? remark;

  /// The neutral profile a remark may draw on: introduction, work and
  /// interests.
  Iterable<String> get remarkSource => [
    ?about?.text,
    if (work case final work?) '${work.title}：${work.text}',
    for (final item in interests)
      item.text.isEmpty ? item.title : '${item.title}：${item.text}',
  ];

  ProfileView withRemark(String? value) => ProfileView(
    about: about,
    coreTags: coreTags,
    workItems: workItems,
    interests: interests,
    keywords: keywords,
    memory: memory,
    organizing: organizing,
    running: running,
    action: action,
    local: local,
    canSeeSources: canSeeSources,
    canForget: canForget,
    canEditAbout: canEditAbout,
    canForgetMemory: canForgetMemory,
    remark: value == null || value.trim().isEmpty ? null : value.trim(),
    photos: photos,
  );

  /// The same view with what the photos show.
  ProfileView withPhotos(ProfilePhotos? value) => ProfileView(
    about: about,
    coreTags: coreTags,
    workItems: workItems,
    interests: interests,
    keywords: keywords,
    memory: memory,
    organizing: organizing,
    running: running,
    action: action,
    local: local,
    canSeeSources: canSeeSources,
    canForget: canForget,
    canEditAbout: canEditAbout,
    canForgetMemory: canForgetMemory,
    remark: remark,
    photos: value,
  );

  static const shownInterests = 5, shownTags = 3;

  bool get hasContent =>
      about != null ||
      workItems.isNotEmpty ||
      interests.isNotEmpty ||
      coreTags.isNotEmpty ||
      (photos?.hasContent ?? false);

  /// Truly nothing: no content, nothing being read and nothing to fix.
  bool get isEmpty => !hasContent && !organizing && action == null;

  /// The same view without what is waiting to be forgotten.
  ProfileView without(Set<String> hidden) {
    if (hidden.isEmpty) return this;
    bool keep(ProfileItem item) => !hidden.contains(item.key);
    List<ProfileItem> list(List<ProfileItem> items) =>
        items.where(keep).toList();
    return ProfileView(
      about: about != null && keep(about!) ? about : null,
      coreTags: list(coreTags),
      // Hiding the whole card's key hides every item; an item's key, just it.
      workItems: work != null && keep(work!) ? list(workItems) : const [],
      interests: list(interests),
      keywords: list(keywords),
      memory: list(memory),
      organizing: organizing,
      running: running,
      action: action,
      local: local,
      canSeeSources: canSeeSources,
      canForget: canForget,
      canEditAbout: canEditAbout,
      canForgetMemory: canForgetMemory,
      remark: remark,
      // Photo labels are counts, not profile entries: nothing to forget.
      photos: photos,
    );
  }

  /// Local mode: the device's own profile result, the user's introduction
  /// and remembered entries, plus the generator's state.
  factory ProfileView.local({
    Map<String, dynamic>? value,
    String written = '',
    List<LocalMemoryEntry> memory = const [],
    bool organizing = false,
    bool running = false,
    String? code,
    bool reconnect = false,
    // Another device's results (space-source-sync §3.3): read, not changed.
    bool readOnly = false,
  }) {
    value = addressUser(value);
    final entries = [
      for (final entry in value?['entries'] as List? ?? const [])
        if (entry is Map && (entry['kind'] ?? 'profile') == 'profile') entry,
    ];
    Map? entry(String key) => entries.where((e) => e['key'] == key).firstOrNull;
    List<Map<String, dynamic>> items(String key) {
      final found = entry(key);
      if (found == null) return const [];
      if (found['items'] is List) {
        return newestProfileItems([
          for (final item in found['items'] as List)
            if (item is Map) Map<String, dynamic>.from(item),
        ]);
      }
      // A legacy single-text section reads as one item.
      final text = '${found['text'] ?? ''}'.trim();
      if (text.isEmpty) return const [];
      return [
        {
          'title': text,
          'text': '',
          'label': text,
          'refs': found['evidence_ids'],
        },
      ];
    }

    List<String> refs(Object? value) =>
        value is List ? value.whereType<String>().toList() : const [];

    final novaAbout = '${entry('about')?['text'] ?? ''}'.trim();
    final about = written.trim().isNotEmpty
        ? ProfileItem(
            section: 'about',
            title: '',
            text: written.trim(),
            author: ProfileAuthor.you,
          )
        : novaAbout.isEmpty
        ? null
        : ProfileItem(
            section: 'about',
            title: '',
            text: novaAbout,
            names: [novaAbout],
            refs: refs(entry('about')?['evidence_ids']),
          );
    final work = items('work');
    final interests = profileInterestItems(items('interests'));
    final keywords = profileKeywordItems(items('keywords'));
    return ProfileView._assemble(
      about: about,
      work: [
        for (final item in work)
          ProfileItem(
            section: 'work',
            title: '${item['title'] ?? ''}'.trim(),
            text: '${item['text'] ?? ''}'.trim(),
            names: ['${item['title'] ?? ''}'],
            refs: refs(item['refs']),
            addedAt: item['added_at'] as String?,
          ),
      ],
      interests: [
        for (final item in interests)
          ProfileItem(
            section: 'interests',
            title: item['label'] as String,
            text: item['detail'] as String? ?? '',
            names: [item['label'] as String],
            refs: refs(item['refs']),
            addedAt: item['added_at'] as String?,
          ),
      ],
      keywords: [
        for (final item in keywords)
          ProfileItem(
            section: 'keywords',
            title: item['text'] as String,
            text: '',
            names: [item['text'] as String],
            refs: refs(item['refs']),
            addedAt: item['added_at'] as String?,
          ),
      ],
      memory: [
        for (final entry in memory.reversed)
          ProfileItem(
            section: 'memory',
            title: entry.text,
            text: entry.text,
            memoryId: entry.id,
            kind: entry.kind,
            quote: entry.quote,
            addedAt: entry.createdAt.toUtc().toIso8601String(),
          ),
      ],
      organizing: organizing,
      running: running,
      action:
          profileActionCodes[code] ??
          (reconnect ? ProfileAction.connectors : null),
      local: true,
      canSeeSources: true,
      canForget: !readOnly,
      canEditAbout: true,
      canForgetMemory: true,
    );
  }

  /// Space mode: the Host's profile presentation and memory. What the phone
  /// may change comes from the Host's capabilities ([canEdit] for profile
  /// entries and the introduction, [canForgetMemory] for memory); [sources]
  /// is set only on the owner's devices.
  factory ProfileView.space(
    Map<String, dynamic> draft, {
    String written = '',
    List<Object?> memory = const [],
    bool canEdit = false,
    bool canForgetMemory = false,
    bool canSeeSources = false,
    bool organizing = false,
  }) {
    final generated =
        draft['source'] != 'empty' &&
        [
          draft['about'],
          draft['work'],
          draft['interest_items'],
          draft['interests'],
          draft['keywords'],
        ].any(
          (value) => value is String
              ? value.trim().isNotEmpty
              : value is List && value.isNotEmpty,
        );
    final shown = '${draft['about'] ?? ''}'.trim();
    final ProfileItem? about;
    if (draft['about_author'] case final String author) {
      // A Host that says who wrote the introduction decides it.
      about = shown.isEmpty
          ? null
          : author == 'you'
          ? ProfileItem(
              section: 'about',
              title: '',
              text: shown,
              author: ProfileAuthor.you,
            )
          : ProfileItem(
              section: 'about',
              title: '',
              text: shown,
              names: [shown],
              ids: const ['about'],
            );
    } else {
      // Older Hosts: a generated profile replaces the introduction typed
      // before manual editing was removed; before one exists the Host
      // projects that text.
      final typed = shown.isNotEmpty ? shown : written.trim();
      about = generated
          ? shown.isEmpty
                ? null
                : ProfileItem(section: 'about', title: '', text: shown)
          : typed.isEmpty
          ? null
          : ProfileItem(
              section: 'about',
              title: '',
              text: typed,
              author: ProfileAuthor.you,
            );
    }
    final work = generated
        ? [
            for (final item in draft['work'] as List? ?? const [])
              if (item is Map) Map<String, dynamic>.from(item),
          ]
        : const <Map<String, dynamic>>[];
    // Structured items first; older hosts send "label：detail" strings.
    final interests = !generated
        ? const <Map<String, dynamic>>[]
        : profileInterestItems(
            draft['interest_items'] is List &&
                    (draft['interest_items'] as List).isNotEmpty
                ? draft['interest_items']
                : draft['interests'],
          );
    final keywords = generated
        ? profileKeywordItems(draft['keywords'])
        : const <Map<String, dynamic>>[];
    List<String> ids(Iterable<Map> items) => [
      for (final item in items)
        if (item['id'] case final String id) id,
    ];
    final remembered = [
      for (final entry in memory)
        if (entry is Map &&
            entry['id'] is String &&
            '${entry['text'] ?? ''}'.trim().isNotEmpty)
          entry,
    ]..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
    return ProfileView._assemble(
      about: about,
      work: [
        for (final item in work)
          ProfileItem(
            section: 'work',
            title: '${item['title'] ?? ''}'.trim(),
            text: '${item['text'] ?? ''}'.trim(),
            names: ['${item['title'] ?? ''}'],
            ids: ids([item]),
            addedAt: item['added_at'] as String?,
          ),
      ],
      organizing: organizing,
      interests: [
        for (final item in interests)
          ProfileItem(
            section: 'interests',
            title: item['label'] as String,
            text: item['detail'] as String? ?? '',
            names: [item['label'] as String],
            ids: ids([item]),
            addedAt: item['added_at'] as String?,
          ),
      ],
      keywords: [
        for (final item in keywords)
          ProfileItem(
            section: 'keywords',
            title: item['text'] as String,
            text: '',
            names: [item['text'] as String],
            ids: ids([item]),
            addedAt: item['added_at'] as String?,
          ),
      ],
      memory: [
        for (final entry in remembered)
          ProfileItem(
            section: 'memory',
            title: '${entry['text']}'.trim(),
            text: '${entry['text']}'.trim(),
            memoryId: entry['id'] as String,
            kind: '${entry['kind'] ?? ''}',
            version: entry['version'],
            editable: entry['editable'] != false,
            addedAt: entry['created_at'] as String?,
          ),
      ],
      canSeeSources: canSeeSources,
      canForget: canEdit,
      canEditAbout: canEdit,
      canForgetMemory: canForgetMemory,
    );
  }

  /// Shared by both modes: a keyword that names an interest shows once, as
  /// the interest, and the hero carries the newest three that are left.
  factory ProfileView._assemble({
    ProfileItem? about,
    List<ProfileItem> work = const [],
    List<ProfileItem> interests = const [],
    List<ProfileItem> keywords = const [],
    List<ProfileItem> memory = const [],
    bool organizing = false,
    bool running = false,
    ProfileAction? action,
    bool local = false,
    bool canSeeSources = false,
    bool canForget = false,
    bool canEditAbout = false,
    bool canForgetMemory = false,
  }) {
    final interestNames = {
      for (final item in interests) profileEntryKey(item.title),
    };
    final seen = <String>{};
    final tags = [
      for (final item in keywords)
        if (!interestNames.contains(profileEntryKey(item.title)) &&
            seen.add(profileEntryKey(item.title)))
          item,
    ];
    return ProfileView(
      about: about,
      coreTags: tags.take(shownTags).toList(),
      workItems: work,
      interests: interests,
      keywords: keywords,
      memory: memory,
      // Skeletons only stand in for a profile that has never been written.
      organizing:
          organizing &&
          about == null &&
          work.isEmpty &&
          interests.isEmpty &&
          keywords.isEmpty,
      running: running,
      action: action,
      local: local,
      canSeeSources: canSeeSources,
      canForget: canForget,
      canEditAbout: canEditAbout,
      canForgetMemory: canForgetMemory,
    );
  }
}
