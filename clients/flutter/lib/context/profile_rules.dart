/// Profile shape rules shared word for word with the desktop runtime
/// (runtime/src/model/profile-rules.ts); runtime/test/profile-rules.test.ts
/// fails when the two copies differ.
library;

/// What the published profile looks like, for the compaction that writes it.
const profileShapeRules =
    '''画像的形状：about分三段，段与段之间用一个换行分开。第一段一到两句，写{user}的身份和主要职责。第二段两到三句，写{user}的性格和做事方式，例如怎么做决定、推进事情的节奏、对质量和细节的要求、给反馈和分派工作的方式；写具体表现，不写空泛的形容词，不写口头禅、说话长短、语气这类表达习惯；只依据style条目和本人自己发的消息，依据不足时整段省略。第三段一句，写近期的重心。work每条只写一件持续推进的事，不把几件不相干的事拼成一条；一次性的事务不写成work。keywords写领域词和技术词，不重复work的标题。''';

/// What a style observation is, for the per-batch observation.
const profileStyleRule =
    '''style记录本人的性格和做事方式，每条一个特点，写具体表现，例如怎么做决定、推进事情的节奏、对质量和细节的要求、给反馈和分派工作的方式；不写口头禅、说话长短、语气这类表达习惯，不写空泛的形容词；只依据本人自己发的消息，至少两条不同的消息都能看出来才写。''';
