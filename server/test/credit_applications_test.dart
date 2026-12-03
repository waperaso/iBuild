import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ibuild_server/ibuild_server.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const password = 'Pilot-2026-demo';
const testDatabaseUrl = 'postgres://ibuild:ibuild@localhost:5433/ibuild_test?sslmode=disable';
final pdf = Uint8List.fromList('%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n'.codeUnits);
const requiredNew = ['charter', 'financials', 'permit', 'land', 'estimate', 'business_plan'];

void main() {
  late AppDatabase db;
  late Handler handler;
  late Connection lock;
  late Directory files;

  setUpAll(() async {
    await _ensureTestDatabase();
    lock = await Connection.openFromUrl(testDatabaseUrl);
    await lock.execute('SELECT pg_advisory_lock(424242)');
    db = await AppDatabase.open(testDatabaseUrl);
    await db.migrate('migrations');
    await db.truncateAll();
    await seedDemo(db, password);
    await ensureBankCabinet(db, password);
    files = await Directory.systemTemp.createTemp('ibuild_credit_');
    handler = buildHandler(db: db, env: _env(files.path));
  });

  tearDownAll(() async {
    await db.close();
    await lock.execute('SELECT pg_advisory_unlock(424242)');
    await lock.close();
    await files.delete(recursive: true);
  });

  Future<Map<String, String>> banks(Client c) async {
    final r = await c.send('GET', '/api/banks');
    expect(r.status, 200);
    return {
      for (final b in (r.body!['banks'] as List).cast<Map<String, dynamic>>()) b['name'] as String: b['id'] as String,
    };
  }

  test('a developer applies to two banks; each bank sees only its copy and decides', () async {
    final dev = Client(handler);
    expect((await dev.login('a.director', password)).status, 200);
    final catalog = await banks(dev);
    expect(catalog.keys, containsAll(['Банк Навои', 'Банк Чиланзара']));

    final created = await dev.send('POST', '/api/projects', csrf: true, json: {
      'name': 'ЖК Заявка',
      'address': 'Ташкент, Мирабадский район, 7',
    });
    expect(created.status, 201);
    final projectId = created.body!['id'] as String;

    // The old instant link by tax number is gone.
    final old = await dev.send('POST', '/api/projects/$projectId/bank', csrf: true, json: {'inn': '300000010'});
    expect(old.status, 404);

    // A contractor of the same company does not see the object's financing.
    final contractor = Client(handler);
    expect((await contractor.login('a.contractor', password)).status, 200);
    expect((await contractor.send('GET', '/api/projects/$projectId/financing')).status, 404);

    final draft = await dev.send('POST', '/api/projects/$projectId/financing', csrf: true, json: {
      'kind': 'new',
      'bankIds': [catalog['Банк Навои'], catalog['Банк Чиланзара']],
      'amount': '25 000 000 000',
      'termMonths': 36,
      'ownFunds': '8000000000',
      'ownWorksPercent': '32,5',
      'escrowNote': 'Эскроу в Банке Навои, 20208000900000000001',
      'registryId': 'SQ-2026-0042',
      'purpose': 'Строительство двух жилых корпусов',
    });
    expect(draft.status, 201, reason: '${draft.body}');
    expect(
      (await dev.send('PATCH', '/api/projects/$projectId/financing', csrf: true, json: {})).status,
      isNot(200),
    );
    expect(
      (await dev.send('PATCH', '/api/credit-applications/${draft.body!['id']}', csrf: true, json: {'ownWorksPercent': '130'})).status,
      400,
    );
    final appId = draft.body!['id'] as String;

    var sent = await dev.send('POST', '/api/credit-applications/$appId/submit', csrf: true, json: {'consent': false});
    expect(sent.status, 400);
    sent = await dev.send('POST', '/api/credit-applications/$appId/submit', csrf: true, json: {'consent': true});
    expect(sent.status, 400);
    expect(sent.body!['message'], contains('телефон'));
    expect(
      (await dev.send('PATCH', '/api/credit-applications/$appId', csrf: true, json: {'contactPhone': '+998 90 000 00 00'})).status,
      200,
    );
    sent = await dev.send('POST', '/api/credit-applications/$appId/submit', csrf: true, json: {'consent': true});
    expect(sent.status, 400);
    expect(sent.body!['message'], contains('Приложите'));

    for (final code in requiredNew) {
      final up = await dev.upload('/api/credit-applications/$appId/files/$code?name=$code.pdf', pdf);
      expect(up.status, 201, reason: '$code ${up.body}');
    }
    expect((await dev.upload('/api/credit-applications/$appId/files/nonsense?name=x.pdf', pdf)).status, 400);

    sent = await dev.send('POST', '/api/credit-applications/$appId/submit', csrf: true, json: {'consent': true});
    expect(sent.status, 200, reason: '${sent.body}');
    final copies = (sent.body!['sent'] as List).cast<Map<String, dynamic>>();
    expect(copies.map((c) => c['bank']), ['Банк Навои', 'Банк Чиланзара']);
    final navoiApp = copies.first['id'] as String;
    final chilApp = copies.last['id'] as String;
    expect(navoiApp, appId);

    // Sending twice is refused, and a sent application cannot be edited.
    expect((await dev.send('POST', '/api/credit-applications/$appId/submit', csrf: true, json: {'consent': true})).status, 409);
    expect((await dev.send('PATCH', '/api/credit-applications/$appId', csrf: true, json: {'purpose': 'x'})).status, 409);

    // Bank Navoi: the new application, its papers, nothing about the other bank.
    final navoi = Client(handler);
    final signed = await navoi.login('a.observer', password);
    expect((signed.body!['bank'] as Map)['applicationsNew'], 1);
    final list = await navoi.send('GET', '/api/bank/applications?tab=new');
    expect(list.status, 200);
    expect((list.body!['items'] as List).single['id'], navoiApp);
    final view = await navoi.send('GET', '/api/bank/applications/$navoiApp');
    expect(view.status, 200);
    expect(view.body!['status'], 'in_review');
    expect(view.body!.containsKey('target_bank_ids'), isFalse);
    expect(view.body!['own_works_percent'], '32.5');
    expect(view.body!['escrow_note'], contains('Эскроу'));
    expect(view.body!['registry_id'], 'SQ-2026-0042');
    expect(view.body!['consent_text'], contains('«Банк Навои»'));
    expect(view.body!['consent_text'], isNot(contains('Чиланзар')));
    final fileId = ((view.body!['files'] as List).first as Map)['id'] as String;
    final file = await navoi.raw('GET', '/api/bank/applications/$navoiApp/files/$fileId');
    expect(file.statusCode, 200);
    expect(file.headers['content-type'], 'application/pdf');

    // The other bank's copy is not visible to Bank Navoi, nor Navoi's to a developer of another company.
    expect((await navoi.send('GET', '/api/bank/applications/$chilApp')).status, 404);
    final stranger = Client(handler);
    expect((await stranger.login('b.director', password)).status, 200);
    expect((await stranger.send('GET', '/api/credit-applications/$navoiApp')).status, 404);
    expect((await stranger.send('GET', '/api/projects/$projectId/financing')).status, 404);

    // The expert reads but does not answer.
    final expert = Client(handler);
    expect((await expert.login('a.expert', password)).status, 200);
    expect((await expert.send('GET', '/api/bank/applications/$navoiApp')).status, 200);
    expect((await expert.send('POST', '/api/bank/applications/$navoiApp/decline', csrf: true, json: {'note': 'нет'})).status, 403);

    // More papers, the answer, then the decision.
    expect(
      (await navoi.send('POST', '/api/bank/applications/$navoiApp/request-info', csrf: true, json: {'note': 'Нужен график продаж по кварталам'})).status,
      200,
    );
    var mine = await dev.send('GET', '/api/credit-applications/$navoiApp');
    expect(mine.body!['status'], 'info_requested');
    expect(mine.body!['info_request'], 'Нужен график продаж по кварталам');
    expect((await dev.send('POST', '/api/credit-applications/$navoiApp/reply', csrf: true, json: {'note': ''})).status, 400);
    expect((await dev.upload('/api/credit-applications/$navoiApp/files/other?name=sales.pdf', pdf)).status, 201);
    expect((await dev.send('POST', '/api/credit-applications/$navoiApp/reply', csrf: true, json: {'note': 'График приложен'})).status, 200);
    // The answer reached only Navoi: the Chilanzar copy keeps its own six papers.
    final chilFiles = await db.owner.execute(
      Sql.named('SELECT count(*)::int FROM credit_application_files WHERE application_id = @id::uuid'),
      parameters: {'id': chilApp},
    );
    expect(chilFiles.first[0], 6);

    expect(
      (await navoi.send('POST', '/api/bank/applications/$navoiApp/approve', csrf: true, json: {'limit': '20000000000'})).status,
      400,
    );
    final approved = await navoi.send('POST', '/api/bank/applications/$navoiApp/approve', csrf: true, json: {
      'limit': '20000000000',
      'until': '2028-12-31',
      'ref': 'Протокол КК №41 от 03.12.2026',
      'note': 'Залог — права на участок',
    });
    expect(approved.status, 200, reason: '${approved.body}');
    expect((await navoi.send('POST', '/api/bank/applications/$navoiApp/decline', csrf: true, json: {'note': 'x'})).status, 409);

    final financing = await dev.send('GET', '/api/projects/$projectId/financing');
    final facilities = (financing.body!['facilities'] as List).cast<Map<String, dynamic>>();
    expect(facilities.single['bank'], 'Банк Навои');
    expect(facilities.single['limit'], '20000000000.00');
    final source = await db.owner.execute(
      Sql.named('SELECT name, amount::text, bank_id::text FROM funding_sources WHERE project_id = @p::uuid'),
      parameters: {'p': projectId},
    );
    expect(source.single[0], 'Кредит: Банк Навои');
    expect(source.single[1], '20000000000.00');
    expect(source.single[2], catalog['Банк Навои']);

    // Chilanzar declines its own copy with a reason the developer sees.
    final chil = Client(handler);
    expect((await chil.login('b.observer', password)).status, 200);
    expect((await chil.send('GET', '/api/bank/applications/$navoiApp')).status, 404);
    expect((await chil.send('POST', '/api/bank/applications/$chilApp/decline', csrf: true, json: {'note': ''})).status, 400);
    expect(
      (await chil.send('POST', '/api/bank/applications/$chilApp/decline', csrf: true, json: {'note': 'Не финансируем Мирабадский район в 2026 году'})).status,
      200,
    );
    mine = await dev.send('GET', '/api/credit-applications/$chilApp');
    expect(mine.body!['status'], 'declined');
    expect(mine.body!['decision_note'], contains('Мирабадский'));

    // A bank already on the object cannot be applied to again.
    final again = await dev.send('POST', '/api/projects/$projectId/financing', csrf: true, json: {
      'kind': 'new',
      'bankIds': [catalog['Банк Навои']],
      'amount': '1000',
      'termMonths': 12,
      'purpose': 'x',
      'contactPhone': '1',
    });
    for (final code in requiredNew) {
      await dev.upload('/api/credit-applications/${again.body!['id']}/files/$code?name=a.pdf', pdf);
    }
    final refused = await dev.send('POST', '/api/credit-applications/${again.body!['id']}/submit', csrf: true, json: {'consent': true});
    expect(refused.status, 409);
    expect((await dev.send('DELETE', '/api/credit-applications/${again.body!['id']}', csrf: true)).status, 200);
  });

  test('an object with a bank asks a second bank to confirm an existing credit; old tranches stay put', () async {
    final dev = Client(handler);
    expect((await dev.login('a.director', password)).status, 200);
    final catalog = await banks(dev);
    final navoiObject = await db.owner.execute("SELECT id::text FROM projects WHERE name = 'ЖК Навои' LIMIT 1");
    final projectId = navoiObject.first[0]! as String;
    await bankReconcile(db);
    final before = await db.owner.execute(
      Sql.named('SELECT t.id::text, t.bank_id::text FROM bank_tranches t JOIN funding_requests fr ON fr.id = t.request_id WHERE fr.project_id = @p::uuid ORDER BY 1'),
      parameters: {'p': projectId},
    );

    final draft = await dev.send('POST', '/api/projects/$projectId/financing', csrf: true, json: {
      'kind': 'existing',
      'bankIds': [catalog['Банк Чиланзара'], catalog['Банк Навои']],
    });
    expect(draft.status, 400);
    final ok = await dev.send('POST', '/api/projects/$projectId/financing', csrf: true, json: {
      'kind': 'existing',
      'bankIds': [catalog['Банк Чиланзара']],
      'agreementNo': 'КД-118/26',
      'agreementDate': '2026-10-01',
      'contactPhone': '+998 71 200 00 01',
    });
    expect(ok.status, 201);
    final id = ok.body!['id'] as String;
    expect((await dev.send('POST', '/api/credit-applications/$id/submit', csrf: true, json: {'consent': true})).status, 200);

    final chil = Client(handler);
    expect((await chil.login('b.observer', password)).status, 200);
    final list = await chil.send('GET', '/api/bank/applications');
    expect((list.body!['items'] as List).map((i) => (i as Map)['kind']), contains('existing'));
    expect(
      (await chil.send('POST', '/api/bank/applications/$id/approve', csrf: true, json: {
        'limit': '6000000000',
        'ref': 'Кредитный договор КД-118/26 от 01.10.2026',
      }))
          .status,
      200,
    );
    final banksOnObject = await db.owner.execute(
      Sql.named('SELECT count(*)::int FROM project_facilities WHERE project_id = @p::uuid'),
      parameters: {'p': projectId},
    );
    expect(banksOnObject.first[0], 2);
    // The catalog for this object no longer offers the banks already on it.
    final offered = await dev.send('GET', '/api/banks?project=$projectId');
    expect(
      {for (final b in (offered.body!['banks'] as List).cast<Map<String, dynamic>>()) b['name']: b['linked']},
      {'Банк Навои': true, 'Банк Чиланзара': true},
    );
    // Another company's object tells nothing about its banks.
    final stranger = Client(handler);
    expect((await stranger.login('b.director', password)).status, 200);
    final foreign = await stranger.send('GET', '/api/banks?project=$projectId');
    expect((foreign.body!['banks'] as List).every((b) => (b as Map)['linked'] == false), isTrue);

    await bankReconcile(db);
    final after = await db.owner.execute(
      Sql.named('SELECT t.id::text, t.bank_id::text FROM bank_tranches t JOIN funding_requests fr ON fr.id = t.request_id WHERE fr.project_id = @p::uuid ORDER BY 1'),
      parameters: {'p': projectId},
    );
    expect([for (final r in after) '${r[0]}:${r[1]}'], [for (final r in before) '${r[0]}:${r[1]}']);
  });

  test('a bank admin closes the bank to new applications', () async {
    final admin = Client(handler);
    expect((await admin.login('a.bankadmin', password)).status, 200);
    final specialist = Client(handler);
    expect((await specialist.login('a.observer', password)).status, 200);
    expect((await specialist.send('POST', '/api/bank/offer', csrf: true, json: {'accepts': false})).status, 403);
    expect((await admin.send('POST', '/api/bank/offer', csrf: true, json: {'accepts': false, 'note': 'Пауза до 2027'})).status, 200);

    final dev = Client(handler);
    expect((await dev.login('b.director', password)).status, 200);
    final r = await dev.send('GET', '/api/banks');
    final navoi = (r.body!['banks'] as List).cast<Map<String, dynamic>>().singleWhere((b) => b['name'] == 'Банк Навои');
    expect(navoi['accepts'], isFalse);
    expect(navoi['note'], 'Пауза до 2027');
    expect((await admin.send('POST', '/api/bank/offer', csrf: true, json: {'accepts': true})).status, 200);
  });
}

AppEnv _env(String fileRoot) {
  return AppEnv(
    databaseUrl: testDatabaseUrl,
    host: 'localhost',
    port: 8080,
    seedOnStart: false,
    seedPassword: password,
    webRoot: null,
    cookieSecure: false,
    migrationsDir: 'migrations',
    sessionTtl: const Duration(hours: 12),
    loginFailureLimit: 5,
    loginWindow: const Duration(minutes: 15),
    fileRoot: fileRoot,
  );
}

Future<void> _ensureTestDatabase() async {
  final admin = Pool<void>.withUrl('postgres://ibuild:ibuild@localhost:5433/ibuild?sslmode=disable');
  try {
    final existing = await admin.execute("SELECT 1 FROM pg_database WHERE datname = 'ibuild_test'");
    if (existing.isEmpty) await admin.execute('CREATE DATABASE ibuild_test');
  } finally {
    await admin.close();
  }
}

class Call {
  Call(this.status, this.body);
  final int status;
  final Map<String, dynamic>? body;
}

class Client {
  Client(this.handler);

  final Handler handler;
  final cookies = <String, String>{};
  String? csrf;

  Future<Call> login(String login, String password) async {
    await send('GET', '/api/auth/csrf');
    return send('POST', '/api/auth/login', json: {'login': login, 'password': password}, csrf: true);
  }

  Map<String, String> _headers({bool csrf = false}) => {
        if (cookies.isNotEmpty) 'cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
        if (csrf && this.csrf != null) 'x-csrf-token': this.csrf!,
      };

  Future<Response> raw(String method, String path) async =>
      handler(Request(method, Uri.parse('http://localhost$path'), headers: _headers()));

  Future<Call> upload(String path, Uint8List bytes) async {
    final response = await handler(Request(
      'POST',
      Uri.parse('http://localhost$path'),
      headers: {..._headers(csrf: true), 'content-type': 'application/octet-stream'},
      body: bytes,
    ));
    return _read(response);
  }

  Future<Call> send(String method, String path, {Map<String, dynamic>? json, bool csrf = false}) async {
    final response = await handler(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {..._headers(csrf: csrf), if (json != null) 'content-type': 'application/json'},
      body: json == null ? null : jsonEncode(json),
    ));
    return _read(response);
  }

  Future<Call> _read(Response response) async {
    for (final line in response.headersAll['set-cookie'] ?? const <String>[]) {
      final first = line.split(';').first;
      final separator = first.indexOf('=');
      if (separator <= 0) continue;
      final name = first.substring(0, separator).trim();
      final value = first.substring(separator + 1).trim();
      if (line.toLowerCase().contains('max-age=0') || value.isEmpty) {
        cookies.remove(name);
      } else {
        cookies[name] = value;
      }
      if (name == 'ibuild_csrf') csrf = value;
    }
    final raw = await response.readAsString();
    Map<String, dynamic>? body;
    if (raw.isNotEmpty && raw.startsWith('{')) {
      body = (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v));
    }
    if (body?['csrfToken'] is String) csrf = body!['csrfToken'] as String;
    return Call(response.statusCode, body);
  }
}
