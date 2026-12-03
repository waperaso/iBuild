import 'dart:io';
import 'dart:typed_data';

import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'bank_common.dart' show BankFailure, bankAudit, bankMoneyFormat;
import 'bank_data.dart';
import 'db.dart';
import 'env.dart';
import 'http_util.dart';
import 'mailbox.dart' show deliverInternal;
import 'money.dart';
import 'passwords.dart';
import 'photo_meta.dart' show sha256Bytes;
import 'requests.dart' show sniff, photoMaxBytes, pdfMaxBytes;

part 'financing_support.dart';

/// Financing applications: a developer sends the papers of an object to one or
/// several banks on the platform, and the bank answers. Only the bank's own
/// decision opens a credit line for the object (project_facilities). A
/// developer whose object already has a credit asks that bank to confirm it.
///
/// iBuild carries the application and the papers; it is not a lender, does not
/// score the borrower and does not decide anything.

const _uuid = r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
const _money = bankMoneyFormat;
const consentVersion = 'v1-2026-12';
const _maxBanks = 8;
const _maxFilesPerDoc = 5;
const _maxFiles = 40;

/// Who in a bank answers applications. The rest of the staff only reads them.
const _bankWriters = {'specialist', 'head', 'admin'};
const _live = {'submitted', 'in_review', 'info_requested'};

/// The papers banks usually ask for to finance construction. `kind` says for
/// which application the paper is: a new credit, an existing one, or both.
const creditDocs = <({String code, String title, String hint, bool required, String kind})>[
  (
    code: 'charter',
    title: 'Учредительные документы',
    hint: 'Устав, свидетельство о госрегистрации, решение о назначении руководителя, решение учредителей о привлечении кредита',
    required: true,
    kind: 'new',
  ),
  (
    code: 'financials',
    title: 'Финансовая отчётность',
    hint: 'Баланс (ф. 1) и отчёт о финансовых результатах (ф. 2) за два последних года и последний квартал',
    required: true,
    kind: 'new',
  ),
  (
    code: 'permit',
    title: 'Разрешение на строительство',
    hint: 'Разрешительный документ на объект и регистрация начала работ в Инспекции по контролю в строительстве',
    required: true,
    kind: 'new',
  ),
  (
    code: 'land',
    title: 'Документы на земельный участок',
    hint: 'Право постоянного пользования или аренды, выписка из кадастра',
    required: true,
    kind: 'new',
  ),
  (
    code: 'estimate',
    title: 'Проектно-сметная документация',
    hint: 'Сводный сметный расчёт и положительное заключение экспертизы проекта',
    required: true,
    kind: 'new',
  ),
  (
    code: 'business_plan',
    title: 'Бизнес-план или ТЭО',
    hint: 'Финансовая модель, план продаж, источники погашения и график строительства',
    required: true,
    kind: 'new',
  ),
  (
    code: 'own_works',
    title: 'Работы за собственные средства',
    hint: 'Акты выполненных работ (ф. 2) и справки о стоимости (ф. 3) по уже сделанному за свои деньги',
    required: false,
    kind: 'new',
  ),
  (
    code: 'contracts',
    title: 'Договоры подряда и график работ',
    hint: 'Договор с генподрядчиком, календарный график и график финансирования',
    required: false,
    kind: 'new',
  ),
  (
    code: 'debts',
    title: 'Кредиты в других банках и обороты',
    hint: 'Справки о ссудной задолженности и об оборотах по счетам за 12 месяцев',
    required: false,
    kind: 'new',
  ),
  (
    code: 'collateral',
    title: 'Залоговое обеспечение',
    hint: 'Документы на предлагаемый залог и отчёт об оценке',
    required: false,
    kind: 'new',
  ),
  (
    code: 'insurance',
    title: 'Страхование',
    hint: 'Полис страхования строительно-монтажных рисков или предложение страховщика',
    required: false,
    kind: 'new',
  ),
  (
    code: 'agreement',
    title: 'Кредитный договор',
    hint: 'Договор с банком или выписка о нём',
    required: false,
    kind: 'existing',
  ),
  (
    code: 'other',
    title: 'Прочие документы',
    hint: 'Всё, что банк попросил дополнительно',
    required: false,
    kind: 'both',
  ),
];

bool _docFits(String code, String kind) =>
    creditDocs.any((d) => d.code == code && (d.kind == 'both' || d.kind == kind));

List<Map<String, Object?>> _docList(String? kind) => [
      for (final d in creditDocs)
        if (kind == null || d.kind == 'both' || d.kind == kind)
          {'code': d.code, 'title': d.title, 'hint': d.hint, 'required': d.required, 'kind': d.kind},
    ];

void mountCreditApplications(Router router, AppDatabase db, AppEnv env) {
  _mountFinancingSupport(router, db);
  router
    ..get('/api/banks', (Request r) => _catalog(r, db))
    ..get('/api/projects/<id>/financing', (Request r, String id) => _financing(r, db, id))
    ..post('/api/projects/<id>/financing', (Request r, String id) => _createDraft(r, db, id))
    ..get('/api/credit-applications/<id>', (Request r, String id) => _developerView(r, db, id))
    ..patch('/api/credit-applications/<id>', (Request r, String id) => _patchDraft(r, db, id))
    ..delete('/api/credit-applications/<id>', (Request r, String id) => _deleteDraft(r, db, id))
    ..post('/api/credit-applications/<id>/files/<code>', (Request r, String id, String code) => _upload(r, db, env, id, code))
    ..delete('/api/credit-applications/<id>/files/<fileId>', (Request r, String id, String fileId) => _removeFile(r, db, id, fileId))
    ..get('/api/credit-applications/<id>/files/<fileId>', (Request r, String id, String fileId) => _developerOpen(r, db, id, fileId))
    ..post('/api/credit-applications/<id>/submit', (Request r, String id) => _submit(r, db, id))
    ..post('/api/credit-applications/<id>/reply', (Request r, String id) => _reply(r, db, id))
    ..post('/api/credit-applications/<id>/withdraw', (Request r, String id) => _withdraw(r, db, id))
    ..get('/api/bank/applications', (Request r) => _bankList(r, db))
    ..get('/api/bank/applications/<id>', (Request r, String id) => _bankView(r, db, id))
    ..get('/api/bank/applications/<id>/files/<fileId>', (Request r, String id, String fileId) => _bankOpen(r, db, id, fileId))
    ..post('/api/bank/applications/<id>/request-info', (Request r, String id) => _requestInfo(r, db, id))
    ..post('/api/bank/applications/<id>/approve', (Request r, String id) => _approve(r, db, id))
    ..post('/api/bank/applications/<id>/decline', (Request r, String id) => _decline(r, db, id))
    ..get('/api/bank/offer', (Request r) => _offer(r, db))
    ..post('/api/bank/offer', (Request r) => _saveOffer(r, db));
}

/// New applications waiting for [bankId], for the badge of the bank's menu.
Future<int> bankNewApplications(AppDatabase db, String bankId) async {
  final rows = await db.owner.execute(
    Sql.named('''
      SELECT (
        (SELECT count(*) FROM credit_applications WHERE bank_id = @bank::uuid AND status = 'submitted')
        + (SELECT count(*) FROM bank_connection_corrections r JOIN project_facilities f ON f.id = r.facility_id
           WHERE f.bank_id = @bank::uuid AND r.status = 'pending')
      )::int
    '''),
    parameters: {'bank': bankId},
  );
  return rows.first[0]! as int;
}

// ---------------------------------------------------------------------------
// Who is asking

Future<Object> _person(Request request, AppDatabase db, {required bool mutating}) async {
  final token = readCookies(request)[sessionCookieName];
  if (token == null || token.isEmpty) return jsonError(401, 'unauthenticated', 'Войдите, чтобы продолжить.');
  final lookup = await db.lookupSession(sha256Hex(token));
  if (lookup.state != SessionState.ok || lookup.user == null) {
    return jsonError(401, 'unauthenticated', 'Войдите, чтобы продолжить.');
  }
  if (mutating) {
    final header = request.headers['x-csrf-token'] ?? '';
    final expected = lookup.csrfToken ?? '';
    if (header.isEmpty || expected.isEmpty || !tokensEqual(header, expected)) {
      return jsonError(403, 'csrf', 'Сессия устарела. Обновите страницу и войдите снова.');
    }
  }
  return lookup.user!;
}

bool _isUuid(String value) => RegExp(_uuid).hasMatch(value);

/// The object as its developer sees it, or null when [userId] is not the
/// developer's director or manager on it. Financing is not shown to the
/// contractor, the site inspector or the bank's observer.
Future<Map<String, Object?>?> _developerObject(AppDatabase db, String projectId, String userId) async {
  if (!_isUuid(projectId)) return null;
  final rows = await bankRows(
    db,
    '''
      SELECT p.id::text AS id, p.name AS name, p.address AS address,
             c.id::text AS developer_id, c.name AS developer, c.inn AS inn, c.is_demo AS demo,
             m.role AS role
      FROM projects p
      JOIN companies c ON c.id = p.company_id
      JOIN project_members m ON m.project_id = p.id AND m.user_id = @user::uuid
      WHERE p.id = @project::uuid AND m.role IN ('director', 'developer')
    ''',
    {'project': projectId, 'user': userId},
  );
  return rows.isEmpty ? null : rows.first;
}

/// The application [id] with its object, when [userId] is its developer.
Future<Map<String, Object?>?> _developerApplication(AppDatabase db, String id, String userId) async {
  if (!_isUuid(id)) return null;
  final rows = await bankRows(
    db,
    '''
      SELECT a.id::text AS id, a.project_id::text AS project_id, a.status AS status, a.kind AS kind,
             a.bank_id::text AS bank_id
      FROM credit_applications a
      JOIN project_members m ON m.project_id = a.project_id AND m.user_id = @user::uuid
      WHERE a.id = @id::uuid AND m.role IN ('director', 'developer')
    ''',
    {'id': id, 'user': userId},
  );
  return rows.isEmpty ? null : rows.first;
}

Future<void> _event(
  Session tx,
  String applicationId,
  String? actorId,
  String side,
  String action, [
  String note = '',
]) async {
  await tx.execute(
    Sql.named('''
      INSERT INTO credit_application_events (application_id, actor_user_id, side, action, note)
      VALUES (@app::uuid, @actor::uuid, @side, @action, @note)
    '''),
    parameters: {'app': applicationId, 'actor': actorId, 'side': side, 'action': action, 'note': note},
  );
}

Future<List<String>> _bankRecipients(AppDatabase db, String bankId, {Set<String> roles = _bankWriters}) async {
  final rows = await bankRows(
    db,
    'SELECT user_id::text AS id FROM bank_staff WHERE bank_id = @bank::uuid AND active AND role = ANY(@roles::text[])',
    {'bank': bankId, 'roles': roles.toList()},
  );
  return [for (final r in rows) r['id']! as String];
}

Future<List<String>> _developerRecipients(AppDatabase db, String projectId) async {
  final rows = await bankRows(
    db,
    '''
      SELECT DISTINCT m.user_id::text AS id FROM project_members m
      JOIN users u ON u.id = m.user_id
      WHERE m.project_id = @project::uuid AND m.role IN ('director', 'developer') AND u.active
    ''',
    {'project': projectId},
  );
  return [for (final r in rows) r['id']! as String];
}

Future<void> _notify(AppDatabase db, String senderId, List<String> to, String subject, String body) async {
  final recipients = to.where((id) => id != senderId).toList();
  if (recipients.isEmpty) return;
  try {
    await deliverInternal(db, senderId: senderId, recipientIds: recipients, subject: subject, body: body);
  } catch (error) {
    stderr.writeln('credit application notice failed: $error');
  }
}

// ---------------------------------------------------------------------------
// Developer: catalog, the object's financing, drafts

Future<Response> _catalog(Request request, AppDatabase db) async {
  final opened = await _person(request, db, mutating: false);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  // With an object of the developer, the catalog also says which banks already
  // finance it or have its application, so they are not offered again.
  final projectId = request.url.queryParameters['project'] ?? '';
  final object = projectId.isEmpty ? null : await _developerObject(db, projectId, user.id);
  final rows = await bankRows(
    db,
    '''
      SELECT c.id::text AS id, c.name AS name, c.inn AS inn, p.department AS department,
             COALESCE(o.accepts, true) AS accepts, COALESCE(o.note, '') AS note,
             EXISTS (SELECT 1 FROM project_facilities f WHERE f.project_id = @project::uuid AND f.bank_id = c.id) AS linked,
             EXISTS (SELECT 1 FROM credit_applications a WHERE a.project_id = @project::uuid AND a.bank_id = c.id
                     AND a.status IN ('submitted', 'in_review', 'info_requested')) AS pending
      FROM bank_profiles p
      JOIN companies c ON c.id = p.company_id
      LEFT JOIN bank_offers o ON o.bank_id = c.id
      WHERE c.is_demo = COALESCE((SELECT is_demo FROM companies WHERE id = @company::uuid), false)
      ORDER BY c.name
    ''',
    {'company': user.companyId, 'project': object == null ? '00000000-0000-0000-0000-000000000000' : projectId},
  );
  return bankOk({'banks': rows});
}

Future<Response> _financing(Request request, AppDatabase db, String projectId) async {
  final opened = await _person(request, db, mutating: false);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final object = await _developerObject(db, projectId, user.id);
  if (object == null) return jsonError(404, 'not_found', 'Объект не найден.');
  final facilities = await bankRows(
    db,
    '''
      SELECT f.id::text AS id, f.bank_id::text AS bank_id, c.name AS bank,
             to_char(f.credit_limit, $_money) AS limit, to_char(f.issued_amount, $_money) AS issued,
             f.utilize_until AS until, f.funding_paused AS paused, f.retired_at AS retired_at
      FROM project_facilities f JOIN companies c ON c.id = f.bank_id
      WHERE f.project_id = @project::uuid
      ORDER BY c.name
    ''',
    {'project': projectId},
  );
  final applications = await bankRows(
    db,
    '''
      SELECT a.id::text AS id, a.kind AS kind, a.status AS status,
             a.bank_id::text AS bank_id, COALESCE(c.name, '') AS bank,
             to_char(a.amount, $_money) AS amount, a.term_months AS term_months,
             a.submitted_at AS submitted_at, a.decided_at AS decided_at,
             a.info_request AS info_request, a.decision_note AS decision_note,
             to_char(a.approved_limit, $_money) AS approved_limit, a.approved_until AS approved_until,
             a.updated_at AS updated_at, a.assisted, a.suggested_bank_name,
             cardinality(a.target_bank_ids) > 0 AS bank_selected,
             (SELECT array_agg(b.name ORDER BY b.name) FROM companies b WHERE b.id = ANY (a.target_bank_ids)) AS targets
      FROM credit_applications a LEFT JOIN companies c ON c.id = a.bank_id
      WHERE a.project_id = @project::uuid
      ORDER BY (a.status = 'draft') DESC, a.updated_at DESC
    ''',
    {'project': projectId},
  );
  return bankOk({
    'object': {'id': object['id'], 'name': object['name'], 'developer': object['developer']},
    'facilities': facilities,
    'applications': applications,
    'docs': _docList(null),
    'corrections': await _correctionRows(db, 'f.project_id = @project::uuid', {'project': projectId}),
  });
}

/// Reads the editable fields of a draft. Returns an error message or the
/// values to store.
Object _readDraft(Map<String, Object?> body, {required String kind}) {
  final values = <String, Object?>{};
  String text(String key, int max) {
    final raw = body[key];
    final value = raw is String ? raw.trim() : '';
    return value.length > max ? value.substring(0, max) : value;
  }

  if (body.containsKey('amount')) {
    final raw = body['amount'];
    final text = raw is num ? raw.toString() : (raw is String ? raw : '');
    if (text.trim().isEmpty) {
      values['amount'] = null;
    } else {
      final money = normalizeMoney(text);
      if (money == null) return 'Сумма — положительное число, до двух знаков после запятой.';
      values['amount'] = money;
    }
  }
  if (body.containsKey('ownFunds')) {
    final raw = body['ownFunds'];
    final text = raw is num ? raw.toString() : (raw is String ? raw : '');
    if (text.trim().isEmpty || text.trim() == '0') {
      values['own_funds'] = text.trim() == '0' ? '0.00' : null;
    } else {
      final money = normalizeMoney(text);
      if (money == null) return 'Собственные средства — число, до двух знаков после запятой.';
      values['own_funds'] = money;
    }
  }
  if (body.containsKey('termMonths')) {
    final raw = body['termMonths'];
    final months = raw is int ? raw : int.tryParse('${raw ?? ''}'.trim());
    if (raw != null && '$raw'.trim().isNotEmpty && (months == null || months <= 0 || months > 360)) {
      return 'Срок — целое число месяцев от 1 до 360.';
    }
    values['term_months'] = months;
  }
  if (body.containsKey('ownWorksPercent')) {
    final raw = '${body['ownWorksPercent'] ?? ''}'.trim().replaceAll(',', '.');
    if (raw.isEmpty) {
      values['own_works_percent'] = null;
    } else {
      final percent = double.tryParse(raw);
      if (percent == null || percent < 0 || percent > 100) return 'Доля работ за свои средства — число от 0 до 100.';
      values['own_works_percent'] = percent.toStringAsFixed(2);
    }
  }
  if (body.containsKey('purpose')) values['purpose'] = text('purpose', 2000);
  if (body.containsKey('escrowNote')) values['escrow_note'] = text('escrowNote', 300);
  if (body.containsKey('registryId')) values['registry_id'] = text('registryId', 120);
  if (body.containsKey('agreementNo')) values['agreement_no'] = text('agreementNo', 120);
  if (body.containsKey('agreementDate')) {
    final raw = body['agreementDate'];
    if (raw == null || (raw is String && raw.trim().isEmpty)) {
      values['agreement_date'] = null;
    } else {
      final day = bankDateInput(raw);
      if (day == null) return 'Дата договора — в формате ГГГГ-ММ-ДД.';
      values['agreement_date'] = day;
    }
  }
  if (body.containsKey('contactName')) values['contact_name'] = text('contactName', 200);
  if (body.containsKey('contactPhone')) values['contact_phone'] = text('contactPhone', 60);
  if (body.containsKey('bankIds')) {
    final raw = body['bankIds'];
    if (raw is! List) return 'Выберите банки.';
    final ids = <String>{};
    for (final item in raw) {
      if (item is! String || !_isUuid(item)) return 'Выберите банки из списка.';
      ids.add(item.toLowerCase());
    }
    if (ids.length > _maxBanks) return 'Можно отправить заявку не больше чем в $_maxBanks банков сразу.';
    if (kind == 'existing' && ids.length > 1) return 'Действующий кредит подтверждает один банк.';
    values['target_bank_ids'] = ids.toList();
  }
  return values;
}

Future<Response> _createDraft(Request request, AppDatabase db, String projectId) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final object = await _developerObject(db, projectId, user.id);
  if (object == null) return jsonError(404, 'not_found', 'Объект не найден.');
  final body = await bankBody(request);
  if (body == null) return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  final kind = body['kind'];
  if (kind != 'new' && kind != 'existing') {
    return jsonError(400, 'validation', 'Выберите: новый кредит или подтверждение действующего.');
  }
  final read = _readDraft(body, kind: kind as String);
  if (read is String) return jsonError(400, 'validation', read);
  final values = read as Map<String, Object?>;
  final created = await db.owner.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        INSERT INTO credit_applications (project_id, developer_id, kind, created_by, contact_name)
        VALUES (@project::uuid, @developer::uuid, @kind, @user::uuid, @contact)
        RETURNING id::text
      '''),
      parameters: {
        'project': projectId,
        'developer': object['developer_id'],
        'kind': kind,
        'user': user.id,
        'contact': user.name,
      },
    );
    final id = rows.first[0]! as String;
    await _store(tx, id, values);
    await _event(tx, id, user.id, 'developer', 'created');
    return id;
  });
  return jsonResponse(201, {'id': created});
}

Future<void> _store(Session tx, String id, Map<String, Object?> values) async {
  if (values.isEmpty) return;
  const casts = {
    'amount': '::numeric',
    'own_funds': '::numeric',
    'own_works_percent': '::numeric',
    'term_months': '::int',
    'agreement_date': '::date',
    'target_bank_ids': '::uuid[]',
  };
  final sets = [for (final key in values.keys) '$key = @$key${casts[key] ?? ''}'];
  await tx.execute(
    Sql.named('UPDATE credit_applications SET ${sets.join(', ')}, updated_at = now() WHERE id = @id::uuid'),
    parameters: {...values, 'id': id},
  );
}

Future<Response> _patchDraft(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (app['status'] != 'draft') return jsonError(409, 'conflict', 'Отправленную заявку изменить нельзя.');
  final body = await bankBody(request);
  if (body == null) return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  final read = _readDraft(body, kind: app['kind']! as String);
  if (read is String) return jsonError(400, 'validation', read);
  await db.owner.runTx((tx) => _store(tx, id, read as Map<String, Object?>));
  return bankOk({'ok': true});
}

Future<Response> _deleteDraft(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (app['status'] != 'draft') {
    return jsonError(409, 'conflict', 'Отправленную заявку нельзя удалить — её можно отозвать.');
  }
  final files = await bankRows(db, 'SELECT storage_path FROM credit_application_files WHERE application_id = @id::uuid', {'id': id});
  await db.owner.execute(Sql.named('DELETE FROM credit_applications WHERE id = @id::uuid'), parameters: {'id': id});
  for (final f in files) {
    try {
      await File(f['storage_path']! as String).delete();
    } catch (_) {}
  }
  return bankOk({'ok': true});
}

/// The whole application with its papers and history, as both sides see it.
Future<Map<String, Object?>> _details(AppDatabase db, String id, {required bool forBank}) async {
  final head = (await bankRows(
    db,
    '''
      SELECT a.id::text AS id, a.kind AS kind, a.status AS status,
             a.project_id::text AS project_id, p.name AS object, p.address AS address,
             p.latitude AS latitude, p.longitude AS longitude,
             a.developer_id::text AS developer_id, d.name AS developer, d.inn AS developer_inn, d.contact AS developer_contact,
             a.bank_id::text AS bank_id, COALESCE(b.name, '') AS bank,
             a.target_bank_ids::text[] AS target_bank_ids,
             to_char(a.amount, $_money) AS amount, a.term_months AS term_months,
             to_char(a.own_funds, $_money) AS own_funds, a.purpose AS purpose,
             trim_scale(a.own_works_percent)::text AS own_works_percent,
             a.escrow_note AS escrow_note, a.registry_id AS registry_id,
             a.agreement_no AS agreement_no, a.agreement_date AS agreement_date,
             a.contact_name AS contact_name, a.contact_phone AS contact_phone,
             a.assisted, a.suggested_bank_name,
             a.consent_at AS consent_at, a.consent_version AS consent_version, a.consent_text AS consent_text,
             COALESCE(cu.name, '') AS consent_by,
             a.submitted_at AS submitted_at, a.info_request AS info_request,
             a.decided_at AS decided_at, COALESCE(du.name, '') AS decided_by,
             a.decision_ref AS decision_ref, a.decision_note AS decision_note,
             to_char(a.approved_limit, $_money) AS approved_limit, a.approved_until AS approved_until,
             a.created_at AS created_at, a.updated_at AS updated_at,
             (SELECT f.retired_at FROM project_facilities f WHERE f.id = a.facility_id) AS retired_at
      FROM credit_applications a
      JOIN projects p ON p.id = a.project_id
      JOIN companies d ON d.id = a.developer_id
      LEFT JOIN companies b ON b.id = a.bank_id
      LEFT JOIN users cu ON cu.id = a.consent_user_id
      LEFT JOIN users du ON du.id = a.decided_by
      WHERE a.id = @id::uuid
    ''',
    {'id': id},
  ))
      .first;
  final files = await bankRows(
    db,
    '''
      SELECT id::text AS id, doc_code AS code, file_name AS name, content_type AS content_type,
             size_bytes AS size, added_after_submit AS later, created_at AS created_at
      FROM credit_application_files WHERE application_id = @id::uuid
      ORDER BY created_at
    ''',
    {'id': id},
  );
  final events = await bankRows(
    db,
    '''
      SELECT e.side AS side, e.action AS action, e.note AS note, e.created_at AS at,
             COALESCE(u.name, '') AS actor
      FROM credit_application_events e LEFT JOIN users u ON u.id = e.actor_user_id
      WHERE e.application_id = @id::uuid
      ORDER BY e.created_at
    ''',
    {'id': id},
  );
  final kind = head['kind']! as String;
  final result = <String, Object?>{
    ...head,
    'files': files,
    'events': events,
    'docs': _docList(kind),
  };
  if (forBank) {
    // A bank sees only its own copy: not the other banks the developer chose.
    result.remove('target_bank_ids');
    final other = await bankRows(
      db,
      '''
        SELECT count(*)::int AS objects,
               to_char(COALESCE(sum(f.credit_limit), 0), $_money) AS limit,
               to_char(COALESCE(sum(f.issued_amount), 0), $_money) AS issued
        FROM project_facilities f JOIN projects p ON p.id = f.project_id
        WHERE f.bank_id = @bank::uuid AND p.company_id = @developer::uuid
      ''',
      {'bank': head['bank_id'], 'developer': head['developer_id']},
    );
    result['relationship'] = other.first;
  } else {
    final targets = await bankRows(
      db,
      'SELECT id::text AS id, name FROM companies WHERE id = ANY (@ids::uuid[]) ORDER BY name',
      {'ids': (head['target_bank_ids'] as List?)?.cast<String>() ?? const <String>[]},
    );
    result['targets'] = targets;
  }
  return result;
}

Future<Response> _developerView(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: false);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  final details = await _details(db, id, forBank: false);
  final project = await _developerObject(db, app['project_id']! as String, user.id);
  details['consentPreview'] = _consentText(
    user: user.name,
    developer: '${project?['developer'] ?? ''}',
    inn: '${project?['inn'] ?? ''}',
    object: '${details['object']}',
    banks: [for (final t in (details['targets'] as List? ?? const [])) '${(t as Map)['name']}'],
  );
  return bankOk(details);
}

String _consentText({
  required String user,
  required String developer,
  required String inn,
  required String object,
  required List<String> banks,
}) {
  final list = banks.isEmpty ? '—' : banks.map((b) => '«$b»').join(', ');
  return 'Я, $user, действую от имени $developer (ИНН $inn) и подтверждаю, что вправе подавать эту заявку. '
      'Даю согласие на передачу сведений заявки по объекту «$object» и приложенных документов, '
      'включая персональные данные руководителей и учредителей, в банк(и): $list — для рассмотрения заявки на финансирование, '
      'а также на запрос этими банками кредитной информации о компании в кредитных бюро. '
      'Понимаю, что iBuild передаёт заявку и документы, но не является кредитором, не оценивает заёмщика и не принимает решений о кредитовании; '
      'решение и условия определяет каждый банк по своим правилам и может запросить оригиналы или документы, подписанные ЭЦП.';
}

// ---------------------------------------------------------------------------
// Papers

Future<Response> _upload(Request request, AppDatabase db, AppEnv env, String id, String code) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  final status = app['status']! as String;
  if (status != 'draft' && status != 'info_requested') {
    return jsonError(409, 'conflict', 'Документы добавляются в черновик или когда банк запросил дополнительные.');
  }
  if (!_docFits(code, app['kind']! as String)) return jsonError(400, 'validation', 'Неизвестный вид документа.');
  final body = await readAtMost(request.read(), pdfMaxBytes);
  if (body.overflow) return jsonError(400, 'validation', 'Файл больше 10 МБ.');
  if (body.bytes.isEmpty) return jsonError(400, 'validation', 'Добавьте файл.');
  final detected = sniff(body.bytes);
  if (detected == null) return jsonError(400, 'validation', 'Подойдёт PDF или фото (JPEG, PNG, WebP).');
  if (detected.kind == 'photo' && body.bytes.length > photoMaxBytes) {
    return jsonError(400, 'validation', 'Фото больше 5 МБ.');
  }
  final counts = await db.owner.execute(
    Sql.named('''
      SELECT count(*)::int, count(*) FILTER (WHERE doc_code = @code)::int
      FROM credit_application_files WHERE application_id = @id::uuid
    '''),
    parameters: {'id': id, 'code': code},
  );
  if ((counts.first[0]! as int) >= _maxFiles || (counts.first[1]! as int) >= _maxFilesPerDoc) {
    return jsonError(400, 'validation', 'Слишком много файлов. Объедините их в один PDF.');
  }
  final name = _cleanName(request.url.queryParameters['name'] ?? '');
  final root = env.fileRoot.replaceAll(RegExp(r'/+$'), '');
  final fileId = (await db.owner.execute('SELECT gen_random_uuid()::text')).first[0]! as String;
  final path = '$root/credit/$id/$fileId';
  final file = File(path);
  try {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(body.bytes, flush: true);
  } catch (_) {
    return jsonError(500, 'storage', 'Не удалось сохранить файл.');
  }
  final later = status == 'info_requested';
  try {
    await db.owner.runTx((tx) async {
      await tx.execute(
        Sql.named('''
          INSERT INTO credit_application_files (
            id, application_id, doc_code, storage_path, file_name, content_type, size_bytes, sha256,
            added_after_submit, author_user_id
          ) VALUES (@file::uuid, @id::uuid, @code, @path, @name, @type, @size, @sha, @later, @user::uuid)
        '''),
        parameters: {
          'file': fileId,
          'id': id,
          'code': code,
          'path': path,
          'name': name,
          'type': detected.type,
          'size': body.bytes.length,
          'sha': sha256Bytes(Uint8List.fromList(body.bytes)),
          'later': later,
          'user': user.id,
        },
      );
      await tx.execute(Sql.named('UPDATE credit_applications SET updated_at = now() WHERE id = @id::uuid'), parameters: {'id': id});
      if (later) await _event(tx, id, user.id, 'developer', 'file_added', name);
    });
  } catch (_) {
    try {
      await file.delete();
    } catch (_) {}
    rethrow;
  }
  return jsonResponse(201, {'id': fileId, 'name': name, 'code': code, 'size': body.bytes.length, 'contentType': detected.type});
}

String _cleanName(String raw) {
  var name = raw.replaceAll(RegExp(r'[\\/\x00-\x1f"]'), '_').trim();
  if (name.isEmpty) name = 'document';
  if (name.length > 120) name = name.substring(name.length - 120);
  return name;
}

Future<Response> _removeFile(Request request, AppDatabase db, String id, String fileId) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null || !_isUuid(fileId)) return jsonError(404, 'not_found', 'Файл не найден.');
  final status = app['status']! as String;
  // Papers already sent stay with the bank; only a draft, or a paper added to
  // answer a request and not yet sent back, can be taken away.
  final rows = await bankRows(
    db,
    '''
      DELETE FROM credit_application_files
      WHERE id = @file::uuid AND application_id = @id::uuid
        AND (@status = 'draft' OR (@status = 'info_requested' AND added_after_submit
             AND created_at > COALESCE((SELECT max(created_at) FROM credit_application_events
                                        WHERE application_id = @id::uuid AND action = 'info_requested'), now())))
      RETURNING storage_path
    ''',
    {'file': fileId, 'id': id, 'status': status},
  );
  if (rows.isEmpty) return jsonError(409, 'conflict', 'Этот файл уже у банка — удалить его нельзя.');
  final path = rows.first['storage_path']! as String;
  final shared = await bankRows(db, 'SELECT 1 FROM credit_application_files WHERE storage_path = @path LIMIT 1', {'path': path});
  if (shared.isEmpty) {
    try {
      await File(path).delete();
    } catch (_) {}
  }
  return bankOk({'ok': true});
}

Response _send(Map<String, Object?> stored) {
  final file = File(stored['storage_path']! as String);
  final name = Uri.encodeComponent(stored['file_name']! as String);
  return Response.ok(
    file.openRead(),
    headers: {
      'content-type': stored['content_type']! as String,
      'content-length': '${stored['size_bytes']}',
      'cache-control': 'private, no-store',
      'x-content-type-options': 'nosniff',
      'content-disposition': "inline; filename*=UTF-8''$name",
    },
  );
}

Future<Response> _openFile(AppDatabase db, String id, String fileId) async {
  if (!_isUuid(fileId)) return jsonError(404, 'not_found', 'Файл не найден.');
  final rows = await bankRows(
    db,
    '''
      SELECT storage_path, file_name, content_type, size_bytes FROM credit_application_files
      WHERE id = @file::uuid AND application_id = @id::uuid
    ''',
    {'file': fileId, 'id': id},
  );
  if (rows.isEmpty || !await File(rows.first['storage_path']! as String).exists()) {
    return jsonError(404, 'not_found', 'Файл не найден.');
  }
  return _send(rows.first);
}

Future<Response> _developerOpen(Request request, AppDatabase db, String id, String fileId) async {
  final opened = await _person(request, db, mutating: false);
  if (opened is Response) return opened;
  final app = await _developerApplication(db, id, (opened as UserRecord).id);
  if (app == null) return jsonError(404, 'not_found', 'Файл не найден.');
  return _openFile(db, id, fileId);
}

// ---------------------------------------------------------------------------
// Sending, answering, withdrawing

Future<Response> _submit(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (app['status'] != 'draft') return jsonError(409, 'conflict', 'Заявка уже отправлена.');
  final body = await bankBody(request);
  if (body == null) return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  if (body['consent'] != true) {
    return jsonError(400, 'validation', 'Подтвердите согласие на передачу данных в выбранные банки.');
  }
  final projectId = app['project_id']! as String;
  final object = await _developerObject(db, projectId, user.id);
  if (object == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  final draft = (await bankRows(
    db,
    '''
      SELECT kind, amount, term_months, purpose, agreement_no, agreement_date, contact_phone,
             target_bank_ids::text[] AS banks
      FROM credit_applications WHERE id = @id::uuid
    ''',
    {'id': id},
  ))
      .first;
  final kind = draft['kind']! as String;
  final bankIds = (draft['banks'] as List?)?.cast<String>() ?? const <String>[];
  if (bankIds.isEmpty) return jsonError(400, 'validation', 'Выберите хотя бы один банк.');
  if (kind == 'new') {
    if (draft['amount'] == null) return jsonError(400, 'validation', 'Укажите сумму кредита.');
    if (draft['term_months'] == null) return jsonError(400, 'validation', 'Укажите срок кредита в месяцах.');
    if ((draft['purpose'] as String).trim().isEmpty) return jsonError(400, 'validation', 'Опишите цель кредита.');
  } else {
    if ((draft['agreement_no'] as String).trim().isEmpty || draft['agreement_date'] == null) {
      return jsonError(400, 'validation', 'Укажите номер и дату кредитного договора.');
    }
  }
  if ((draft['contact_phone'] as String).trim().isEmpty) {
    return jsonError(400, 'validation', 'Укажите телефон для связи с банком.');
  }
  final have = {
    for (final r in await bankRows(db, 'SELECT DISTINCT doc_code FROM credit_application_files WHERE application_id = @id::uuid', {'id': id}))
      r['doc_code']! as String,
  };
  final missing = [
    for (final d in creditDocs)
      if (d.required && (d.kind == kind || d.kind == 'both') && !have.contains(d.code)) d.title,
  ];
  if (missing.isNotEmpty) return jsonError(400, 'validation', 'Приложите: ${missing.join(', ')}.');

  final banks = await bankRows(
    db,
    '''
      SELECT c.id::text AS id, c.name AS name, COALESCE(o.accepts, true) AS accepts,
             EXISTS (SELECT 1 FROM project_facilities f WHERE f.project_id = @project::uuid AND f.bank_id = c.id) AS linked,
             EXISTS (SELECT 1 FROM credit_applications a WHERE a.project_id = @project::uuid AND a.bank_id = c.id
                     AND a.status IN ('submitted', 'in_review', 'info_requested')) AS pending
      FROM companies c
      JOIN bank_profiles p ON p.company_id = c.id
      LEFT JOIN bank_offers o ON o.bank_id = c.id
      WHERE c.id = ANY (@ids::uuid[]) AND c.is_demo = @demo
    ''',
    {'ids': bankIds, 'project': projectId, 'demo': object['demo'] == true},
  );
  if (banks.length != bankIds.length) return jsonError(400, 'validation', 'Выберите банки из списка.');
  for (final b in banks) {
    if (b['accepts'] != true) return jsonError(400, 'validation', 'Банк «${b['name']}» сейчас не принимает заявки через iBuild.');
    if (b['pending'] == true) return jsonError(409, 'conflict', 'В банк «${b['name']}» заявка по этому объекту уже отправлена.');
    if (b['linked'] == true) return jsonError(409, 'conflict', 'Банк «${b['name']}» уже подключён к этому объекту.');
  }
  banks.sort((a, b) => bankIds.indexOf(a['id']! as String).compareTo(bankIds.indexOf(b['id']! as String)));

  final sent = <({String id, String bankId, String bank})>[];
  try {
  await db.owner.runTx((tx) async {
    final locked = await tx.execute(
      Sql.named("SELECT 1 FROM credit_applications WHERE id = @id::uuid AND status = 'draft' FOR UPDATE"),
      parameters: {'id': id},
    );
    if (locked.isEmpty) throw const BankFailure(409, 'conflict', 'Заявка уже отправлена.');
    for (var i = 0; i < banks.length; i++) {
      final bank = banks[i];
      final consent = _consentText(
        user: user.name,
        developer: '${object['developer']}',
        inn: '${object['inn']}',
        object: '${object['name']}',
        banks: ['${bank['name']}'],
      );
      String appId;
      if (i == 0) {
        appId = id;
      } else {
        final copy = await tx.execute(
          Sql.named('''
            INSERT INTO credit_applications (
              project_id, developer_id, target_bank_ids, kind, amount, term_months, own_funds, own_works_percent,
              escrow_note, registry_id, purpose,
              agreement_no, agreement_date, contact_name, contact_phone, source_application_id, created_by, created_at
            )
            SELECT project_id, developer_id, target_bank_ids, kind, amount, term_months, own_funds, own_works_percent,
                   escrow_note, registry_id, purpose,
                   agreement_no, agreement_date, contact_name, contact_phone, id, created_by, created_at
            FROM credit_applications WHERE id = @id::uuid
            RETURNING id::text
          '''),
          parameters: {'id': id},
        );
        appId = copy.first[0]! as String;
        await tx.execute(
          Sql.named('''
            INSERT INTO credit_application_files (
              application_id, doc_code, storage_path, file_name, content_type, size_bytes, sha256, author_user_id, created_at
            )
            SELECT @app::uuid, doc_code, storage_path, file_name, content_type, size_bytes, sha256, author_user_id, created_at
            FROM credit_application_files WHERE application_id = @id::uuid
          '''),
          parameters: {'app': appId, 'id': id},
        );
      }
      await tx.execute(
        Sql.named('''
          UPDATE credit_applications
          SET bank_id = @bank::uuid, status = 'submitted', submitted_at = now(), updated_at = now(),
              consent_at = now(), consent_user_id = @user::uuid, consent_version = @version, consent_text = @consent
          WHERE id = @app::uuid
        '''),
        parameters: {'bank': bank['id'], 'user': user.id, 'version': consentVersion, 'consent': consent, 'app': appId},
      );
      await _event(tx, appId, user.id, 'developer', 'submitted');
      sent.add((id: appId, bankId: bank['id']! as String, bank: bank['name']! as String));
    }
  });
  } on BankFailure {
    sent.clear();
  }
  if (sent.isEmpty) return jsonError(409, 'conflict', 'Заявка уже отправлена.');
  for (final s in sent) {
    final subject = kind == 'new'
        ? 'Новая заявка на финансирование: ${object['name']}'
        : 'Подтвердите кредит по объекту: ${object['name']}';
    final text = kind == 'new'
        ? '${object['developer']} просит финансирование объекта «${object['name']}». Заявка и документы — в разделе «Заявки».'
        : '${object['developer']} просит подтвердить действующий кредит по объекту «${object['name']}» и подключить объект в iBuild.';
    await _notify(db, user.id, await _bankRecipients(db, s.bankId), subject, text);
  }
  return bankOk({
    'sent': [for (final s in sent) {'id': s.id, 'bankId': s.bankId, 'bank': s.bank}],
  });
}

Future<Response> _reply(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (app['status'] != 'info_requested') return jsonError(409, 'conflict', 'Банк сейчас ничего не запрашивал.');
  final body = await bankBody(request);
  final note = (body?['note'] is String ? body!['note'] as String : '').trim();
  final added = await bankRows(
    db,
    '''
      SELECT count(*)::int AS n FROM credit_application_files
      WHERE application_id = @id::uuid AND added_after_submit
        AND created_at > (SELECT max(created_at) FROM credit_application_events
                          WHERE application_id = @id::uuid AND action = 'info_requested')
    ''',
    {'id': id},
  );
  if (note.isEmpty && (added.first['n']! as int) == 0) {
    return jsonError(400, 'validation', 'Приложите документы или напишите ответ банку.');
  }
  await db.owner.runTx((tx) async {
    await tx.execute(
      Sql.named("UPDATE credit_applications SET status = 'in_review', updated_at = now() WHERE id = @id::uuid"),
      parameters: {'id': id},
    );
    await _event(tx, id, user.id, 'developer', 'answered', note.length > 2000 ? note.substring(0, 2000) : note);
  });
  final object = await _developerObject(db, app['project_id']! as String, user.id);
  await _notify(
    db,
    user.id,
    await _bankRecipients(db, app['bank_id']! as String),
    'Застройщик ответил по заявке: ${object?['name'] ?? ''}',
    'По заявке на финансирование объекта «${object?['name'] ?? ''}» пришёл ответ застройщика.',
  );
  return bankOk({'ok': true});
}

Future<Response> _withdraw(Request request, AppDatabase db, String id) async {
  final opened = await _person(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final app = await _developerApplication(db, id, user.id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (!_live.contains(app['status'])) return jsonError(409, 'conflict', 'Эту заявку уже нельзя отозвать.');
  final body = await bankBody(request);
  final note = (body?['note'] is String ? body!['note'] as String : '').trim();
  await db.owner.runTx((tx) async {
    await tx.execute(
      Sql.named("UPDATE credit_applications SET status = 'withdrawn', updated_at = now() WHERE id = @id::uuid"),
      parameters: {'id': id},
    );
    await _event(tx, id, user.id, 'developer', 'withdrawn', note);
  });
  final object = await _developerObject(db, app['project_id']! as String, user.id);
  await _notify(
    db,
    user.id,
    await _bankRecipients(db, app['bank_id']! as String),
    'Заявка отозвана: ${object?['name'] ?? ''}',
    'Застройщик отозвал заявку на финансирование объекта «${object?['name'] ?? ''}».${note.isEmpty ? '' : ' Причина: $note'}',
  );
  return bankOk({'ok': true});
}

// ---------------------------------------------------------------------------
// Bank

Future<Response> _bankList(Request request, AppDatabase db) async {
  final opened = await bankContext(request, db);
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  final tab = request.url.queryParameters['tab'] ?? 'new';
  final statuses = switch (tab) {
    'work' => ['in_review', 'info_requested'],
    'done' => ['approved', 'declined', 'withdrawn'],
    _ => ['submitted'],
  };
  final rows = await bankRows(
    db,
    '''
      SELECT a.id::text AS id, a.kind AS kind, a.status AS status,
             p.name AS object, p.address AS address, d.name AS developer, d.inn AS developer_inn,
             to_char(a.amount, $_money) AS amount, a.term_months AS term_months,
             a.agreement_no AS agreement_no, a.submitted_at AS submitted_at, a.updated_at AS updated_at,
             to_char(a.approved_limit, $_money) AS approved_limit,
             (SELECT count(*)::int FROM credit_application_files f WHERE f.application_id = a.id) AS files
      FROM credit_applications a
      JOIN projects p ON p.id = a.project_id
      JOIN companies d ON d.id = a.developer_id
      WHERE a.bank_id = @bank::uuid AND a.status = ANY (@statuses::text[])
      ORDER BY a.submitted_at DESC NULLS LAST
    ''',
    {'bank': ctx.bankId, 'statuses': statuses},
  );
  final counts = (await bankRows(
    db,
    '''
      SELECT count(*) FILTER (WHERE status = 'submitted')::int AS new,
             count(*) FILTER (WHERE status IN ('in_review', 'info_requested'))::int AS work,
             count(*) FILTER (WHERE status IN ('approved', 'declined', 'withdrawn'))::int AS done
      FROM credit_applications WHERE bank_id = @bank::uuid
    ''',
    {'bank': ctx.bankId},
  ))
      .first;
  final corrections = switch (tab) {
    'new' => await _correctionRows(db, "f.bank_id = @bank::uuid AND r.status = 'pending'", {'bank': ctx.bankId}),
    'done' => await _correctionRows(db, "f.bank_id = @bank::uuid AND r.status <> 'pending'", {'bank': ctx.bankId}),
    _ => const <Map<String, Object?>>[],
  };
  return bankOk({
    'tab': tab,
    'counts': counts,
    'items': rows,
    'canAnswer': _bankWriters.contains(ctx.actor.role),
    'corrections': corrections,
    'canDecideCorrections': _correctionBankRoles.contains(ctx.actor.role),
  });
}

Future<Map<String, Object?>?> _bankApplication(AppDatabase db, BankCtx ctx, String id) async {
  if (!_isUuid(id)) return null;
  final rows = await bankRows(
    db,
    '''
      SELECT id::text AS id, status, kind, project_id::text AS project_id, developer_id::text AS developer_id
      FROM credit_applications WHERE id = @id::uuid AND bank_id = @bank::uuid AND status <> 'draft'
    ''',
    {'id': id, 'bank': ctx.bankId},
  );
  return rows.isEmpty ? null : rows.first;
}

Future<Response> _bankView(Request request, AppDatabase db, String id) async {
  final opened = await bankContext(request, db);
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  final app = await _bankApplication(db, ctx, id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (app['status'] == 'submitted' && _bankWriters.contains(ctx.actor.role)) {
    await db.owner.runTx((tx) async {
      final moved = await tx.execute(
        Sql.named("UPDATE credit_applications SET status = 'in_review', updated_at = now() WHERE id = @id::uuid AND status = 'submitted' RETURNING 1"),
        parameters: {'id': id},
      );
      if (moved.isNotEmpty) await _event(tx, id, ctx.actor.userId, 'bank', 'opened');
    });
    await bankEvent(db, ctx, 'application_opened', projectId: app['project_id'] as String?, detail: {'application': id});
  }
  final details = await _details(db, id, forBank: true);
  details['canAnswer'] = _bankWriters.contains(ctx.actor.role);
  return bankOk(details);
}

Future<Response> _bankOpen(Request request, AppDatabase db, String id, String fileId) async {
  final opened = await bankContext(request, db);
  if (opened is Response) return opened;
  final app = await _bankApplication(db, opened as BankCtx, id);
  if (app == null) return jsonError(404, 'not_found', 'Файл не найден.');
  return _openFile(db, id, fileId);
}

Future<Object> _bankAnswer(Request request, AppDatabase db, String id) async {
  final opened = await bankContext(request, db, mutating: true, roles: _bankWriters);
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  final app = await _bankApplication(db, ctx, id);
  if (app == null) return jsonError(404, 'not_found', 'Заявка не найдена.');
  if (!_live.contains(app['status'])) return jsonError(409, 'conflict', 'По этой заявке решение уже принято.');
  final body = await bankBody(request);
  if (body == null) return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  return (ctx: ctx, app: app, body: body);
}

Future<String> _objectName(AppDatabase db, String projectId) async {
  final rows = await bankRows(db, 'SELECT name FROM projects WHERE id = @id::uuid', {'id': projectId});
  return rows.isEmpty ? '' : rows.first['name']! as String;
}

Future<Response> _requestInfo(Request request, AppDatabase db, String id) async {
  final answer = await _bankAnswer(request, db, id);
  if (answer is Response) return answer;
  final (:ctx, :app, :body) = answer as ({BankCtx ctx, Map<String, Object?> app, Map<String, Object?> body});
  final note = (body['note'] is String ? body['note'] as String : '').trim();
  if (note.isEmpty) return jsonError(400, 'validation', 'Напишите, какие документы или сведения нужны.');
  if (app['status'] == 'info_requested') return jsonError(409, 'conflict', 'Запрос уже отправлен — ждём ответа застройщика.');
  final text = note.length > 2000 ? note.substring(0, 2000) : note;
  await db.owner.runTx((tx) async {
    await tx.execute(
      Sql.named("UPDATE credit_applications SET status = 'info_requested', info_request = @note, updated_at = now() WHERE id = @id::uuid"),
      parameters: {'id': id, 'note': text},
    );
    await _event(tx, id, ctx.actor.userId, 'bank', 'info_requested', text);
  });
  await bankEvent(db, ctx, 'application_info_requested', projectId: app['project_id'] as String?, detail: {'application': id});
  final name = await _objectName(db, app['project_id']! as String);
  await _notify(
    db,
    ctx.actor.userId,
    await _developerRecipients(db, app['project_id']! as String),
    'Банк запросил документы по заявке: $name',
    'По заявке на финансирование объекта «$name» банк просит: $text',
  );
  return bankOk({'ok': true});
}

Future<Response> _approve(Request request, AppDatabase db, String id) async {
  final answer = await _bankAnswer(request, db, id);
  if (answer is Response) return answer;
  final (:ctx, :app, :body) = answer as ({BankCtx ctx, Map<String, Object?> app, Map<String, Object?> body});
  final rawLimit = body['limit'];
  final limit = normalizeMoney(rawLimit is num ? rawLimit.toString() : (rawLimit is String ? rawLimit : ''));
  if (limit == null) return jsonError(400, 'validation', 'Укажите одобренный лимит.');
  final ref = (body['ref'] is String ? body['ref'] as String : '').trim();
  if (ref.isEmpty) {
    return jsonError(400, 'validation', 'Укажите основание: номер и дату решения кредитного комитета или договора.');
  }
  String? until;
  if (body['until'] != null && '${body['until']}'.trim().isNotEmpty) {
    until = bankDateInput(body['until']);
    if (until == null) return jsonError(400, 'validation', 'Срок освоения — дата в формате ГГГГ-ММ-ДД.');
  }
  final note = (body['note'] is String ? body['note'] as String : '').trim();
  final projectId = app['project_id']! as String;
  final bankName = (await bankRows(db, 'SELECT name FROM companies WHERE id = @id::uuid', {'id': ctx.bankId})).first['name']! as String;
  final result = await db.owner.runTx((tx) async {
    final locked = await tx.execute(
      Sql.named("SELECT status FROM credit_applications WHERE id = @id::uuid FOR UPDATE"),
      parameters: {'id': id},
    );
    if (!_live.contains(locked.first[0])) return 'decided';
    final issued = await tx.execute(
      Sql.named('SELECT issued_amount, retired_at FROM project_facilities WHERE project_id = @p::uuid AND bank_id = @b::uuid FOR UPDATE'),
      parameters: {'p': projectId, 'b': ctx.bankId},
    );
    if (issued.isNotEmpty) {
      if (issued.first[1] != null) return 'retired';
      final already = num.parse(issued.first[0].toString());
      if (num.parse(limit) < already) return 'below_issued';
    }
    final developer = await tx.execute(
      Sql.named('SELECT c.name FROM projects p JOIN companies c ON c.id = p.company_id WHERE p.id = @p::uuid'),
      parameters: {'p': projectId},
    );
    final facility = await tx.execute(
      Sql.named('''
        INSERT INTO project_facilities (project_id, bank_id, developer_name, credit_limit, utilize_until)
        VALUES (@p::uuid, @b::uuid, @developer, @limit::numeric, @until::date)
        ON CONFLICT (project_id, bank_id) DO UPDATE
          SET credit_limit = EXCLUDED.credit_limit,
              utilize_until = COALESCE(EXCLUDED.utilize_until, project_facilities.utilize_until)
        WHERE project_facilities.retired_at IS NULL
        RETURNING id::text
      '''),
      parameters: {'p': projectId, 'b': ctx.bankId, 'developer': developer.first[0], 'limit': limit, 'until': until},
    );
    if (facility.isEmpty) return 'retired';
    final source = await tx.execute(
      Sql.named("SELECT id FROM funding_sources WHERE project_id = @p::uuid AND bank_id = @b::uuid AND kind = 'loan' LIMIT 1"),
      parameters: {'p': projectId, 'b': ctx.bankId},
    );
    if (source.isEmpty) {
      await tx.execute(
        Sql.named('''
          INSERT INTO funding_sources (project_id, name, kind, amount, bank_id)
          VALUES (@p::uuid, @name, 'loan', @limit::numeric, @b::uuid)
        '''),
        parameters: {'p': projectId, 'name': 'Кредит: $bankName', 'limit': limit, 'b': ctx.bankId},
      );
    } else {
      await tx.execute(
        Sql.named('UPDATE funding_sources SET amount = @limit::numeric WHERE id = @id'),
        parameters: {'limit': limit, 'id': source.first[0]},
      );
    }
    await tx.execute(
      Sql.named('''
        UPDATE credit_applications
        SET status = 'approved', decided_at = now(), decided_by = @user::uuid, decision_ref = @ref,
            decision_note = @note, approved_limit = @limit::numeric, approved_until = @until::date,
            facility_id = @facility::uuid, updated_at = now()
        WHERE id = @id::uuid
      '''),
      parameters: {
        'user': ctx.actor.userId,
        'ref': ref,
        'note': note,
        'limit': limit,
        'until': until,
        'facility': facility.first[0],
        'id': id,
      },
    );
    await _event(tx, id, ctx.actor.userId, 'bank', 'approved', [ref, if (note.isNotEmpty) note].join(' · '));
    return 'ok';
  });
  if (result == 'decided') return jsonError(409, 'conflict', 'По этой заявке решение уже принято.');
  if (result == 'retired') return jsonError(409, 'conflict', 'Эта привязка закрыта по решению банка.');
  if (result == 'below_issued') return jsonError(400, 'validation', 'Лимит не может быть меньше уже выданной суммы.');
  await bankEvent(db, ctx, 'application_approved', projectId: projectId, detail: {'application': id, 'limit': limit, 'ref': ref});
  final name = await _objectName(db, projectId);
  await _notify(
    db,
    ctx.actor.userId,
    await _developerRecipients(db, projectId),
    'Банк одобрил финансирование: $name',
    '«$bankName» одобрил финансирование объекта «$name». Лимит и источник финансирования появились на странице объекта; '
        'транши по этому кредиту теперь можно отправлять в банк.${note.isEmpty ? '' : ' Комментарий банка: $note'}',
  );
  return bankOk({'ok': true});
}

Future<Response> _decline(Request request, AppDatabase db, String id) async {
  final answer = await _bankAnswer(request, db, id);
  if (answer is Response) return answer;
  final (:ctx, :app, :body) = answer as ({BankCtx ctx, Map<String, Object?> app, Map<String, Object?> body});
  final note = (body['note'] is String ? body['note'] as String : '').trim();
  if (note.isEmpty) return jsonError(400, 'validation', 'Укажите причину отказа — застройщик её увидит.');
  final text = note.length > 2000 ? note.substring(0, 2000) : note;
  await db.owner.runTx((tx) async {
    await tx.execute(
      Sql.named('''
        UPDATE credit_applications
        SET status = 'declined', decided_at = now(), decided_by = @user::uuid, decision_note = @note, updated_at = now()
        WHERE id = @id::uuid
      '''),
      parameters: {'id': id, 'user': ctx.actor.userId, 'note': text},
    );
    await _event(tx, id, ctx.actor.userId, 'bank', 'declined', text);
  });
  await bankEvent(db, ctx, 'application_declined', projectId: app['project_id'] as String?, detail: {'application': id});
  final name = await _objectName(db, app['project_id']! as String);
  await _notify(
    db,
    ctx.actor.userId,
    await _developerRecipients(db, app['project_id']! as String),
    'Банк отказал по заявке: $name',
    'По заявке на финансирование объекта «$name» банк отказал. Причина: $text',
  );
  return bankOk({'ok': true});
}

Future<Response> _offer(Request request, AppDatabase db) async {
  final opened = await bankContext(request, db);
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  final rows = await bankRows(
    db,
    'SELECT COALESCE(o.accepts, true) AS accepts, COALESCE(o.note, \'\') AS note FROM bank_profiles p LEFT JOIN bank_offers o ON o.bank_id = p.company_id WHERE p.company_id = @bank::uuid',
    {'bank': ctx.bankId},
  );
  final row = rows.isEmpty ? {'accepts': true, 'note': ''} : rows.first;
  return bankOk({...row, 'canEdit': ctx.actor.role == 'admin'});
}

Future<Response> _saveOffer(Request request, AppDatabase db) async {
  final opened = await bankContext(request, db, mutating: true, roles: {'admin'});
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  final body = await bankBody(request);
  if (body == null || body['accepts'] is! bool) return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  final note = (body['note'] is String ? body['note'] as String : '').trim();
  await db.owner.execute(
    Sql.named('''
      INSERT INTO bank_offers (bank_id, accepts, note, updated_at, updated_by)
      VALUES (@bank::uuid, @accepts, @note, now(), @user::uuid)
      ON CONFLICT (bank_id) DO UPDATE SET accepts = EXCLUDED.accepts, note = EXCLUDED.note,
        updated_at = now(), updated_by = EXCLUDED.updated_by
    '''),
    parameters: {'bank': ctx.bankId, 'accepts': body['accepts'], 'note': note.length > 1000 ? note.substring(0, 1000) : note, 'user': ctx.actor.userId},
  );
  await bankEvent(db, ctx, 'offer_changed', detail: {'accepts': body['accepts']});
  return bankOk({'ok': true});
}
