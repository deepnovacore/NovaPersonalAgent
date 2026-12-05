import 'dart:async';
import 'dart:convert';

import '../../agent_core/tool_registry.dart';
import '../../context/secure_persistence.dart';
import '../../personal/local_life.dart';
import '../account_connector.dart';

/// The public id of the "Nova Personal Agent" GitHub OAuth App. Device flow
/// needs no client secret, so nothing private ships in the app.
const githubClientId = String.fromEnvironment(
  'NOVA_GITHUB_CLIENT_ID',
  defaultValue: 'Ov23ctPuBbiN3PBcJYc6',
);
const githubScopes = 'repo read:user';
const _api = 'https://api.github.com';

/// What the user types on github.com/login/device.
class GitHubDeviceCode {
  const GitHubDeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
    required this.interval,
    this.attempt = 0,
  });
  final String deviceCode, userCode;

  /// The sign-in this code belongs to; a later begin, cancel or disconnect
  /// retires it.
  final int attempt;
  final Uri verificationUri;
  final DateTime expiresAt;
  final Duration interval;
}

/// GitHub through the user's own account: one-tap device-flow sign-in and
/// four tools — two reads, two writes the user confirms each time.
class GitHubConnector extends AccountConnector {
  GitHubConnector({
    LifePersistence? persistence,
    ConnectorHttp? http,
    this.clientId = githubClientId,
    DateTime Function()? now,
    Future<void> Function(Duration)? sleep,
  }) : persistence = persistence ?? SecureContextPersistence('nova.github.v1'),
       http = http ?? connectorHttp,
       now = now ?? DateTime.now,
       sleep = sleep ?? Future<void>.delayed;

  final LifePersistence persistence;
  final ConnectorHttp http;
  final String clientId;
  final DateTime Function() now;
  final Future<void> Function(Duration) sleep;

  @override
  String get id => 'github';

  var _state = AccountState.off;
  String? _token, _login;
  var _attempt = 0;
  bool _opened = false;

  @override
  AccountState get state => _state;
  @override
  String? get account => _login;

  void _set(AccountState next) {
    if (_state == next) return;
    _state = next;
    notifyListeners();
  }

  @override
  Future<void> open() async {
    if (_opened) return;
    _opened = true;
    final saved = await persistence.read();
    if (saved == null || saved.isEmpty) return;
    try {
      final value = jsonDecode(saved) as Map;
      _token = value['token'] as String;
      _login = value['login'] as String;
      _set(value['broken'] == true ? AccountState.broken : AccountState.on);
    } catch (_) {
      await persistence.write('');
    }
  }

  /// Asks GitHub for a code the user enters on github.com.
  Future<GitHubDeviceCode> begin() async {
    final attempt = ++_attempt;
    final previous = _state;
    _set(AccountState.connecting);
    try {
      final response = await http(
        'POST',
        Uri.parse('https://github.com/login/device/code'),
        headers: const {'Accept': 'application/json'},
        form: {'client_id': clientId, 'scope': githubScopes},
      );
      final body = response.body;
      if (response.status != 200 ||
          body is! Map ||
          body['device_code'] is! String ||
          body['user_code'] is! String) {
        throw const ConnectorFailure('github_device_code_failed');
      }
      return GitHubDeviceCode(
        deviceCode: body['device_code'] as String,
        userCode: body['user_code'] as String,
        verificationUri: Uri.parse(
          body['verification_uri'] as String? ??
              'https://github.com/login/device',
        ),
        expiresAt: now().add(
          Duration(seconds: (body['expires_in'] as num?)?.toInt() ?? 900),
        ),
        interval: Duration(seconds: (body['interval'] as num?)?.toInt() ?? 5),
        attempt: attempt,
      );
    } catch (_) {
      if (attempt == _attempt) _set(previous);
      rethrow;
    }
  }

  static const _maxTransient = 5;
  static bool _transient(ConnectorFailure f) =>
      f.code == 'unreachable' || f.code == 'invalid_response';

  /// Waits until the user confirms [code] on GitHub, then keeps the token.
  /// Returns false when the user declined, the code expired or [cancel] ran.
  Future<bool> finish(GitHubDeviceCode code) async {
    final attempt = code.attempt;
    var interval = code.interval;
    var transient = 0;
    try {
      while (attempt == _attempt) {
        if (now().isAfter(code.expiresAt)) return false;
        await sleep(interval);
        if (attempt != _attempt) return false;
        final ConnectorResponse response;
        try {
          response = await http(
            'POST',
            Uri.parse('https://github.com/login/oauth/access_token'),
            headers: const {'Accept': 'application/json'},
            form: {
              'client_id': clientId,
              'device_code': code.deviceCode,
              'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
            },
          );
        } on ConnectorFailure catch (failure) {
          if (!_transient(failure) || ++transient > _maxTransient) rethrow;
          continue;
        }
        final body = response.body;
        if (body is! Map) {
          if (++transient > _maxTransient) {
            throw const ConnectorFailure('invalid_response');
          }
          continue;
        }
        transient = 0;
        final token = body['access_token'];
        if (token is String && token.isNotEmpty) {
          if (attempt != _attempt) return false;
          final user = await _request('GET', const ['user'], token: token);
          final login = user is Map ? user['login'] : null;
          if (login is! String || login.isEmpty) {
            throw const ConnectorFailure('invalid_response');
          }
          // Closed, restarted or disconnected while GitHub answered.
          if (attempt != _attempt) return false;
          await persistence.write(jsonEncode({'token': token, 'login': login}));
          _token = token;
          _login = login;
          _set(AccountState.on);
          return true;
        }
        switch (body['error']) {
          case 'authorization_pending':
            continue;
          case 'slow_down':
            final next = (body['interval'] as num?)?.toInt();
            interval = next != null
                ? Duration(seconds: next)
                : interval + const Duration(seconds: 5);
            continue;
          default: // expired_token, access_denied, incorrect_device_code…
            return false;
        }
      }
      return false;
    } finally {
      if (attempt == _attempt && _state == AccountState.connecting) {
        _set(_token == null ? AccountState.off : AccountState.broken);
      }
    }
  }

  /// 17 §2: the token the Space syncs, once [open]ed; null when signed out.
  String? get syncedToken => _token;

  /// 17 §3.1: a token from another device. GitHub names its login; then it
  /// is kept as if signed in here. A token GitHub refuses is not kept.
  Future<void> adopt(String token) async {
    await open();
    if (token == _token) return;
    final attempt = ++_attempt;
    final user = await _request('GET', const ['user'], token: token);
    final login = user is Map ? user['login'] : null;
    if (login is! String || login.isEmpty) {
      throw const ConnectorFailure('invalid_response');
    }
    if (attempt != _attempt) return;
    await persistence.write(jsonEncode({'token': token, 'login': login}));
    _token = token;
    _login = login;
    _set(AccountState.on);
  }

  /// Abandons a sign-in that is waiting on the user.
  void cancel() {
    _attempt++;
    if (_state == AccountState.connecting) {
      _set(_token == null ? AccountState.off : AccountState.broken);
    }
  }

  @override
  Future<void> disconnect() async {
    _attempt++;
    _token = null;
    _login = null;
    await persistence.write('');
    _set(AccountState.off);
  }

  Future<Object?> _request(
    String method,
    List<String> segments, {
    Map<String, String>? query,
    Object? json,
    String? token,
    String accept = 'application/vnd.github+json',
  }) async {
    final bearer = token ?? _token;
    if (bearer == null) throw const ConnectorFailure('unauthorized');
    final response = await http(
      method,
      Uri(
        scheme: 'https',
        host: 'api.github.com',
        pathSegments: segments,
        queryParameters: query == null || query.isEmpty ? null : query,
      ),
      headers: {
        'Authorization': 'Bearer $bearer',
        'Accept': accept,
        'X-GitHub-Api-Version': '2022-11-28',
      },
      json: json,
    );
    final status = response.status;
    if (status == 401) {
      if (token == null && _token != null) {
        await persistence.write(
          jsonEncode({'token': _token, 'login': _login, 'broken': true}),
        );
        _set(AccountState.broken);
      }
      throw ConnectorFailure('unauthorized', status);
    }
    if (status == 403 || status == 429) {
      final remaining = response.headers?.value('x-ratelimit-remaining');
      throw ConnectorFailure(
        status == 429 || remaining == '0' ? 'rate_limited' : 'forbidden',
        status,
      );
    }
    if (status == 404) throw ConnectorFailure('not_found', status);
    if (status == 422) throw ConnectorFailure('invalid_query', status);
    if (status < 200 || status >= 300) {
      throw ConnectorFailure('unreachable', status);
    }
    final body = response.body;
    // Raw file and README reads come back as text; everything else is JSON.
    if (body is Map ||
        body is List ||
        (body is String && accept.contains('raw'))) {
      return body;
    }
    throw const ConnectorFailure('invalid_response');
  }

  // ---- Tools ------------------------------------------------------------

  static const _search = 'github.search',
      _read = 'github.read',
      _createIssue = 'github.create_issue',
      _comment = 'github.comment';

  @override
  List<ToolDefinition> get definitions => _state != AccountState.on
      ? const []
      : [
          ToolDefinition(
            _search,
            'read',
            false,
            {
              'type': 'object',
              'properties': {
                'kind': {
                  'type': 'string',
                  'enum': ['issues', 'prs', 'repos', 'code'],
                  'description': 'What to find. Default issues.',
                },
                'query': {
                  'type': 'string',
                  'maxLength': 500,
                  'description':
                      'Keywords, optionally with GitHub qualifiers such as repo:owner/name, is:open, author:login. Leave empty with kind repos to list the user\'s repositories.',
                },
                'page': {'type': 'integer', 'minimum': 1, 'maximum': 10},
              },
              'required': ['kind'],
              'additionalProperties': false,
            },
            description:
                'Search the user\'s own GitHub (signed in as $_login): issues, pull requests, repositories or code they own or take part in. Use only when the user asks about their GitHub, a repository, an issue or a PR. For public information on the web use web.search instead.',
          ),
          ToolDefinition(
            _read,
            'read',
            false,
            {
              'type': 'object',
              'properties': {
                'target': {
                  'type': 'string',
                  'maxLength': 500,
                  'description':
                      'A github.com link, owner/repo, owner/repo#123, or owner/repo/path/to/file.',
                },
              },
              'required': ['target'],
              'additionalProperties': false,
            },
            description:
                'Read one thing on the user\'s GitHub: an issue or PR with its latest comments, a repository overview with its README, or a file. Use after github.search or when the user gives a GitHub link.',
          ),
          ToolDefinition(
            _createIssue,
            'write',
            true,
            {
              'type': 'object',
              'properties': {
                'repo': {
                  'type': 'string',
                  'maxLength': 200,
                  'description': 'owner/repo',
                },
                'title': {'type': 'string', 'maxLength': 256},
                'body': {'type': 'string', 'maxLength': 60000},
              },
              'required': ['repo', 'title'],
              'additionalProperties': false,
            },
            alwaysConfirm: true,
            description:
                'Open a new issue in one of the user\'s GitHub repositories. Only when the user asks to file or record an issue. The user confirms every call.',
          ),
          ToolDefinition(
            _comment,
            'write',
            true,
            {
              'type': 'object',
              'properties': {
                'target': {
                  'type': 'string',
                  'maxLength': 500,
                  'description':
                      'The issue or PR: a github.com link or owner/repo#123.',
                },
                'body': {'type': 'string', 'maxLength': 60000},
              },
              'required': ['target', 'body'],
              'additionalProperties': false,
            },
            alwaysConfirm: true,
            description:
                'Comment on an issue or pull request on the user\'s GitHub. Only when the user asks to reply or comment. The user confirms every call.',
          ),
        ];

  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    if (_state != AccountState.on) {
      return connectorFailed(
        'github_not_connected',
        message:
            'GitHub is not connected. Tell the user to connect it under Connectors.',
      );
    }
    try {
      return switch (name) {
        _search => connectorText(await _searchText(arguments)),
        _read => connectorText(await _readText(argText(arguments, 'target'))),
        _createIssue => await _createIssueRun(arguments),
        _comment => await _commentRun(arguments),
        _ => connectorFailed('tool_not_allowed'),
      };
    } on ConnectorFailure catch (failure) {
      // A write that may have reached GitHub is not a failure: the journal
      // must record it as unknown so it is never repeated blindly.
      if ((name == _createIssue || name == _comment) &&
          uncertainOutcome(failure)) {
        rethrow;
      }
      return connectorFailed(
        'github_${failure.code}',
        message: switch (failure.code) {
          'unauthorized' =>
            'GitHub refused the sign-in. Tell the user to reconnect GitHub under Connectors.',
          'not_found' =>
            'Not found, or the account cannot see it. Check the owner/repo spelling with github.search.',
          'rate_limited' => 'GitHub rate limit reached. Try again in a minute.',
          _ => null,
        },
      );
    } on FormatException {
      return connectorFailed(
        'github_target_invalid',
        message:
            'Give a github.com link, owner/repo, owner/repo#123 or owner/repo/path.',
      );
    }
  }

  static const _scopeQualifiers = [
    'repo:',
    'org:',
    'user:',
    'involves:',
    'author:',
    'assignee:',
    'mentions:',
    'commenter:',
    'review-requested:',
    'owner:',
  ];

  Future<String> _searchText(Map<String, dynamic> args) async {
    final kind = argText(args, 'kind').isEmpty
        ? 'issues'
        : argText(args, 'kind');
    final query = argText(args, 'query').trim();
    final page =
        '${(args['page'] is num ? (args['page'] as num).toInt().clamp(1, 10) : 1)}';
    final scoped = _scopeQualifiers.any(query.contains);
    if (kind == 'repos') {
      final listed =
          await _request(
                'GET',
                const ['user', 'repos'],
                query: {
                  'sort': 'updated',
                  'per_page': '100',
                  'page': page,
                  'affiliation': 'owner,collaborator,organization_member',
                },
              )
              as List;
      final words = query.toLowerCase().split(RegExp(r'\s+'))
        ..removeWhere((w) => w.isEmpty);
      final hits = listed
          .whereType<Map>()
          .where((r) {
            final hay = '${r['full_name']} ${r['description'] ?? ''}'
                .toLowerCase();
            return words.every(hay.contains);
          })
          .take(20);
      final lines = [
        for (final r in hits)
          '${r['full_name']}${r['private'] == true ? ' (private)' : ''} — ${clip('${r['description'] ?? ''}', 100)} · updated ${('${r['updated_at']}').split('T').first}',
      ];
      return lines.isEmpty ? 'No repositories match.' : lines.join('\n');
    }
    if (kind == 'code') {
      final q = scoped ? query : '$query user:$_login';
      final body =
          await _request(
                'GET',
                const ['search', 'code'],
                query: {'q': q, 'per_page': '20', 'page': page},
              )
              as Map;
      final items = (body['items'] as List? ?? []).whereType<Map>();
      final lines = [
        for (final i in items)
          '${(i['repository'] as Map?)?['full_name']}/${i['path']}',
      ];
      return lines.isEmpty
          ? 'No code matches "$q".'
          : 'Matches for "$q" (${body['total_count']} total):\n${lines.join('\n')}';
    }
    final type = kind == 'prs' ? 'is:pr' : 'is:issue';
    final q = [
      query,
      if (!query.contains('is:pr') && !query.contains('is:issue')) type,
      if (!scoped) 'involves:$_login',
    ].where((e) => e.isNotEmpty).join(' ');
    final body =
        await _request(
              'GET',
              const ['search', 'issues'],
              query: {
                'q': q,
                'per_page': '20',
                'page': page,
                'sort': 'updated',
              },
            )
            as Map;
    final items = (body['items'] as List? ?? []).whereType<Map>();
    final lines = [
      for (final i in items)
        '${_repoOf('${i['repository_url']}')}#${i['number']} [${i['state']}${i['draft'] == true ? ', draft' : ''}] ${clip('${i['title']}', 120)} · ${(i['user'] as Map?)?['login']} · updated ${('${i['updated_at']}').split('T').first}',
    ];
    return lines.isEmpty
        ? 'Nothing matches "$q".'
        : 'Results for "$q" (${body['total_count']} total, page $page):\n${lines.join('\n')}';
  }

  static String _repoOf(String repositoryUrl) =>
      repositoryUrl.replaceFirst('$_api/repos/', '');

  Future<String> _readText(String target) async {
    final t = parseGitHubTarget(target);
    switch (t) {
      case GitHubIssueTarget(:final repo, :final number):
        final issue =
            await _request('GET', [..._repoPath(repo), 'issues', '$number'])
                as Map;
        final isPr = issue['pull_request'] != null;
        final buffer = StringBuffer(
          '${isPr ? 'PR' : 'Issue'} $repo#$number [${issue['state']}] ${issue['title']}\n'
          'by ${(issue['user'] as Map?)?['login']} · opened ${('${issue['created_at']}').split('T').first} · ${issue['comments']} comments\n',
        );
        if (isPr) {
          final pr =
              await _request('GET', [..._repoPath(repo), 'pulls', '$number'])
                  as Map;
          buffer.writeln(
            '${pr['merged'] == true ? 'merged' : 'not merged'} · ${(pr['head'] as Map?)?['ref']} → ${(pr['base'] as Map?)?['ref']} · ${pr['changed_files']} files, +${pr['additions']} −${pr['deletions']}',
          );
        }
        buffer.writeln('\n${clip('${issue['body'] ?? ''}', 1500)}');
        final count = (issue['comments'] as num?)?.toInt() ?? 0;
        if (count > 0) {
          final last = ((count - 1) ~/ 10) + 1;
          final comments =
              await _request(
                    'GET',
                    [..._repoPath(repo), 'issues', '$number', 'comments'],
                    query: {'per_page': '10', 'page': '$last'},
                  )
                  as List;
          buffer.writeln('\nLatest comments:');
          for (final c in comments.whereType<Map>()) {
            buffer.writeln(
              '- ${(c['user'] as Map?)?['login']} (${('${c['created_at']}').split('T').first}): ${clip('${c['body'] ?? ''}', 400)}',
            );
          }
        }
        return buffer.toString();
      case GitHubRepoTarget(:final repo):
        final r = await _request('GET', _repoPath(repo)) as Map;
        var readme = '';
        try {
          final raw = await _request('GET', [
            ..._repoPath(repo),
            'readme',
          ], accept: 'application/vnd.github.raw+json');
          readme = clip('$raw', 2000);
        } on ConnectorFailure catch (f) {
          if (f.code != 'not_found') rethrow;
        }
        return '${r['full_name']}${r['private'] == true ? ' (private)' : ''} — ${r['description'] ?? ''}\n'
            '★${r['stargazers_count']} · ${r['open_issues_count']} open issues/PRs · default branch ${r['default_branch']} · pushed ${('${r['pushed_at']}').split('T').first}\n'
            '${readme.isEmpty ? '' : '\nREADME:\n$readme'}';
      case GitHubFileTarget(:final repo, :final path, :final ref):
        final raw = await _request(
          'GET',
          [..._repoPath(repo), 'contents', ...path.split('/')],
          query: {'ref': ?ref},
          accept: 'application/vnd.github.raw+json',
        );
        if (raw is List) {
          return 'Directory $repo/$path:\n${raw.whereType<Map>().map((e) => '${e['type'] == 'dir' ? 'dir ' : '-'} ${e['name']}').join('\n')}';
        }
        return 'File $repo/$path${ref == null ? '' : ' @ $ref'}:\n$raw';
    }
  }

  Future<Map<String, dynamic>> _createIssueRun(
    Map<String, dynamic> args,
  ) async {
    final repo = argText(args, 'repo').trim();
    final title = argText(args, 'title').trim();
    if (!_validRepo(repo) || title.isEmpty) {
      return connectorFailed(
        'github_arguments_invalid',
        message: 'repo must be owner/repo and title must not be empty.',
      );
    }
    final issue =
        await _request(
              'POST',
              [..._repoPath(repo), 'issues'],
              json: {
                'title': title,
                if (argText(args, 'body').isNotEmpty) 'body': args['body'],
              },
            )
            as Map;
    return connectorText(
      'Opened $repo#${issue['number']}: ${issue['html_url']}',
    );
  }

  Future<Map<String, dynamic>> _commentRun(Map<String, dynamic> args) async {
    final target = parseGitHubTarget(argText(args, 'target'));
    final body = argText(args, 'body').trim();
    if (target is! GitHubIssueTarget || body.isEmpty) {
      return connectorFailed(
        'github_arguments_invalid',
        message:
            'target must be an issue or PR (owner/repo#123 or link) and body must not be empty.',
      );
    }
    final comment =
        await _request(
              'POST',
              [
                ..._repoPath(target.repo),
                'issues',
                '${target.number}',
                'comments',
              ],
              json: {'body': body},
            )
            as Map;
    return connectorText(
      'Commented on ${target.repo}#${target.number}: ${comment['html_url']}',
    );
  }
}

final _ownerPattern = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]*$');
// A repository may start with a dot (`.github`); `.` and `..` are refused below.
final _repoNamePattern = RegExp(r'^[A-Za-z0-9_.-]+$');

bool _plainSegment(String s) =>
    s.isNotEmpty && !s.contains(RegExp(r'[/#?%\\]'));

bool _validRepo(String text) {
  final parts = text.split('/');
  return parts.length == 2 &&
      _ownerPattern.hasMatch(parts[0]) &&
      _repoNamePattern.hasMatch(parts[1]) &&
      parts[1] != '.' &&
      parts[1] != '..';
}

/// The path segments of a validated `owner/repo`, under `/repos`.
List<String> _repoPath(String repo) => ['repos', ...repo.split('/')];

bool _validFilePath(String path) =>
    path.split('/').every((s) => _plainSegment(s) && s != '.' && s != '..');

sealed class GitHubTarget {
  const GitHubTarget(this.repo);
  final String repo;
}

class GitHubRepoTarget extends GitHubTarget {
  const GitHubRepoTarget(super.repo);
}

class GitHubIssueTarget extends GitHubTarget {
  const GitHubIssueTarget(super.repo, this.number);
  final int number;
}

class GitHubFileTarget extends GitHubTarget {
  const GitHubFileTarget(super.repo, this.path, [this.ref]);
  final String path;
  final String? ref;
}

/// Accepts a github.com link, owner/repo, owner/repo#12 or
/// owner/repo/path. Throws [FormatException] otherwise.
final _issueNumber = RegExp(r'^[1-9]\d*$');

GitHubTarget parseGitHubTarget(String raw) {
  const bad = FormatException('github target');
  var text = raw.trim();
  final link = RegExp(
    r'^(?:https?://)?(?:www\.)?github\.com/',
  ).firstMatch(text);
  if (link != null) {
    final uri = Uri.parse(text.startsWith('http') ? text : 'https://$text');
    // pathSegments are percent-decoded: %2F, %23 and %2E%2E show up as what
    // they spell, and are refused rather than followed.
    final parts = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (parts.length < 2 || !parts.every(_plainSegment)) throw bad;
    final repo = '${parts[0]}/${parts[1]}';
    if (!_validRepo(repo)) throw bad;
    if (parts.length >= 4 &&
        (parts[2] == 'issues' || parts[2] == 'pull' || parts[2] == 'pulls')) {
      if (!_issueNumber.hasMatch(parts[3])) throw bad;
      final number = int.parse(parts[3]);
      return GitHubIssueTarget(repo, number);
    }
    if (parts.length >= 5 && (parts[2] == 'blob' || parts[2] == 'tree')) {
      final path = parts.sublist(4).join('/');
      if (!_validFilePath(path)) throw bad;
      return GitHubFileTarget(repo, path, parts[3]);
    }
    return GitHubRepoTarget(repo);
  }
  final issue = RegExp(r'^([^#]+)#([1-9]\d*)$').firstMatch(text);
  if (issue != null) {
    if (!_validRepo(issue[1]!)) throw bad;
    return GitHubIssueTarget(issue[1]!, int.parse(issue[2]!));
  }
  if (_validRepo(text)) return GitHubRepoTarget(text);
  final parts = text.split('/');
  if (parts.length >= 3) {
    final repo = '${parts[0]}/${parts[1]}';
    final path = parts.sublist(2).join('/');
    if (_validRepo(repo) && _validFilePath(path)) {
      return GitHubFileTarget(repo, path);
    }
  }
  throw bad;
}
