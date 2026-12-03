import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'bank_seed.dart';
import 'db.dart';
import 'env.dart';
import 'http_util.dart';
import 'passwords.dart';
import 'registration.dart';
import 'seed.dart';

/// The demo is a separate world inside the same instance. Its companies, users
/// and applications carry `is_demo`. A session opened by a role button is
/// read-only. When a seed password is supplied, the same accounts can also
/// sign in with it and change only the demo world.

/// Role button -> demo login.
const demoLogins = <String, String>{
  'developer': 'a.director',
  'contractor': 'a.contractor',
  'tech': 'a.tech',
  'bank': 'a.observer',
  'bank_expert': 'a.expert',
  'bank_head': 'a.head1',
  'bank_committee': 'a.committee1',
  'bank_risk': 'a.risk',
  'bank_admin': 'a.bankadmin',
};

/// Company INNs written by the demo seed. Real companies never use them.
const _demoInns = [
  '300000000',
  '300000001',
  '300000002',
  '300000010',
  '300000011',
  '300000012',
];

const demoBlockedMessage = 'Это демо: данные учебные, изменения не сохраняются.';

/// Builds the demo world when it is missing. Safe to run on every start.
///
/// [password] is the presentation password. Empty means the accounts are
/// created with a password that is thrown away, so only the role buttons work.
Future<void> seedDemoWorld(AppDatabase db, {String password = ''}) async {
  final existing = await db.companyIdByInn('300000001');
  if (existing == null) {
    final secret = password.isEmpty ? randomToken() : password;
    await seedDemo(db, secret);
    await seedPilotBudgetIfMissing(db, secret);
    await ensurePlatformAdmin(db, secret);
    await ensureBankCabinet(db, secret);
  }
  await db.owner.execute(
    Sql.named('UPDATE companies SET is_demo = true WHERE inn = ANY(@inns)'),
    parameters: {'inns': _demoInns},
  );
  await db.owner.execute('UPDATE users SET is_demo = true WHERE company_id IN (SELECT id FROM companies WHERE is_demo)');
  // A local stand seeded before the demo existed already holds these samples.
  await db.owner.execute(
    "UPDATE applications SET is_demo = true WHERE inn IN ('307412558', '305998114', '200950123')",
  );
  await seedDemoApplications(db, demo: true);
}

/// Refuses every change a demo session tries to make. Returns null when the
/// request may go on.
Future<Response?> demoGuard(Request request, AppDatabase db) async {
  final method = request.method;
  if (method == 'GET' || method == 'HEAD' || method == 'OPTIONS') return null;
  final path = request.url.path;
  if (path == 'api/auth/logout' || path == 'api/demo/login' || path == 'api/auth/login') return null;
  final token = readCookies(request)[sessionCookieName];
  if (token == null || token.isEmpty) return null;
  final lookup = await db.lookupSession(sha256Hex(token));
  // A temporary password was seen by whoever handed it out. Until the owner
  // replaces it, the account may read but not change anything.
  if (lookup.state == SessionState.ok &&
      lookup.user?.mustChangePassword == true &&
      !lookup.demoSession &&
      path != 'api/auth/password') {
    return jsonError(403, 'password_change_required', 'Сначала смените временный пароль.');
  }
  // Only a session started from the demo buttons is read-only. A pilot account
  // that signed in with its password works normally, even though the seeded
  // company it belongs to is also the one the demo shows.
  if (lookup.state != SessionState.ok || !lookup.demoSession) return null;
  return jsonError(403, 'demo_read_only', demoBlockedMessage);
}

class _DemoLimiter {
  final _hits = <String, List<DateTime>>{};

  bool allow(String key, {int perMinute = 20}) {
    final now = DateTime.now();
    final recent = (_hits[key] ?? const <DateTime>[]).where((time) => now.difference(time) < const Duration(minutes: 1)).toList();
    if (recent.length >= perMinute) {
      _hits[key] = recent;
      return false;
    }
    recent.add(now);
    _hits[key] = recent;
    if (_hits.length > 2000) _hits.removeWhere((_, value) => value.isEmpty);
    return true;
  }
}

void mountDemo(
  Router router,
  AppDatabase db,
  AppEnv env,
  Future<Response> Function(UserRecord user, String sessionToken, String csrf) signedIn,
) {
  final limiter = _DemoLimiter();
  router
    ..get('/api/config', (Request request) => jsonResponse(200, {'demoEnabled': env.demoEnabled}))
    ..post('/api/demo/login', (Request request) async {
      if (!env.demoEnabled) return jsonError(404, 'not_found', 'Ничего не найдено.');
      final cookieToken = readCookies(request)[csrfCookieName] ?? '';
      final header = request.headers['x-csrf-token'] ?? '';
      if (header.isEmpty || cookieToken.isEmpty || !tokensEqual(header, cookieToken)) {
        return jsonError(403, 'csrf', 'Сессия устарела. Обновите страницу и войдите снова.');
      }
      if (!limiter.allow(clientAddress(request, trustProxy: env.trustProxy))) {
        return jsonError(429, 'rate_limited', 'Слишком много попыток. Подождите и попробуйте снова.');
      }
      final body = await readJsonObject(request);
      if (body is String) {
        return jsonError(400, 'validation', 'Не получилось обработать запрос. Проверьте данные и попробуйте снова.');
      }
      final login = demoLogins[(body as Map<String, dynamic>)['role']];
      if (login == null) return jsonError(400, 'validation', 'Выберите роль для демо.');
      final user = await db.userByLogin(login);
      // A platform administrator never opens from a role button, even when
      // someone adds one to the list by mistake.
      if (user == null || !user.isDemo || !user.active || user.platformAdmin) {
        return jsonError(404, 'not_found', 'Демо сейчас недоступно.');
      }
      final sessionToken = randomToken();
      final csrf = randomToken();
      await db.insertSession(
        userId: user.id,
        tokenHash: sha256Hex(sessionToken),
        csrfToken: csrf,
        expiresAt: DateTime.now().toUtc().add(env.demoSessionTtl),
        demo: true,
      );
      return signedIn(user, sessionToken, csrf);
    });
}
