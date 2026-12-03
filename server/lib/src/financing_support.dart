part of 'credit_applications.dart';

const _correctionBankRoles = {'head', 'admin'};

void _mountFinancingSupport(Router router, AppDatabase db) {
  router
    ..get('/api/admin/financing', (Request r) => _supportQueue(r, db))
    ..get(
      '/api/admin/financing/<project>/facilities',
      (Request r, String project) => _supportFacilities(r, db, project),
    )
    ..post(
      '/api/admin/financing/<project>/assisted-draft',
      (Request r, String project) => _assistedDraft(r, db, project),
    )
    ..post(
      '/api/admin/financing/<project>/corrections',
      (Request r, String project) => _requestCorrection(r, db, project),
    )
    ..post(
      '/api/bank/connection-corrections/<id>/decision',
      (Request r, String id) => _decideCorrection(r, db, id),
    );
}

Future<Object> _supportAdmin(
  Request request,
  AppDatabase db, {
  bool mutating = false,
}) async {
  final opened = await _person(request, db, mutating: mutating);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  if (!user.platformAdmin) {
    return jsonError(
      403,
      'forbidden',
      'Раздел только для администратора iBuild.',
    );
  }
  return user;
}

Future<List<Map<String, Object?>>> _correctionRows(
  AppDatabase db,
  String filter,
  Map<String, Object?> parameters,
) => bankRows(db, '''
  SELECT r.id::text AS id, f.id::text AS facility_id, p.name AS object, b.name AS bank,
         r.reason, r.status, r.decision_note, r.created_at
  FROM bank_connection_corrections r
  JOIN project_facilities f ON f.id = r.facility_id
  JOIN projects p ON p.id = f.project_id
  JOIN companies b ON b.id = f.bank_id
  WHERE $filter
  ORDER BY (r.status = 'pending') DESC, r.created_at DESC, r.id DESC
  LIMIT 100
''', parameters);

Future<Response> _supportQueue(Request request, AppDatabase db) async {
  final opened = await _supportAdmin(request, db);
  if (opened is Response) return opened;
  final demo = (opened as UserRecord).isDemo;
  final query = request.url.queryParameters['q']?.trim() ?? '';
  final projects = await bankRows(
    db,
    '''
    SELECT p.id::text AS id, p.name, c.name AS developer
    FROM projects p JOIN companies c ON c.id = p.company_id
    WHERE c.is_demo = @demo AND (
      strpos(lower(p.name), lower(@query)) > 0 OR strpos(lower(c.name), lower(@query)) > 0
      OR strpos(c.inn, @query) > 0 OR @query = ''
    )
    ORDER BY p.name, p.id LIMIT 50
  ''',
    {'demo': demo, 'query': query},
  );
  final banks = await bankRows(
    db,
    '''
    SELECT c.id::text AS id, c.name
    FROM companies c JOIN bank_profiles b ON b.company_id = c.id
    WHERE c.is_demo = @demo
    ORDER BY c.name, c.id
  ''',
    {'demo': demo},
  );
  final drafts = await bankRows(
    db,
    '''
    SELECT a.id::text AS id, p.name AS object, a.status, a.kind, a.assisted,
           cardinality(a.target_bank_ids) > 0 AS bank_selected,
           COALESCE(b.name, a.suggested_bank_name) AS bank, a.updated_at
    FROM credit_applications a JOIN projects p ON p.id = a.project_id
    JOIN companies d ON d.id = p.company_id
    LEFT JOIN companies b ON b.id = COALESCE(a.bank_id, a.target_bank_ids[1])
    WHERE a.assisted AND d.is_demo = @demo
    ORDER BY a.updated_at DESC, a.id DESC LIMIT 100
  ''',
    {'demo': demo},
  );
  final corrections = await _correctionRows(
    db,
    'EXISTS (SELECT 1 FROM companies d WHERE d.id = p.company_id AND d.is_demo = @demo) AND b.is_demo = @demo',
    {'demo': demo},
  );
  return bankOk({
    'projects': projects,
    'banks': banks,
    'applications': drafts,
    'corrections': corrections,
  });
}

Future<Response> _supportFacilities(
  Request request,
  AppDatabase db,
  String project,
) async {
  final opened = await _supportAdmin(request, db);
  if (opened is Response) return opened;
  if (!_isUuid(project)) {
    return jsonError(404, 'not_found', 'Объект не найден.');
  }
  final rows = await bankRows(
    db,
    '''
    SELECT f.id::text AS id, b.name AS bank
    FROM project_facilities f JOIN companies b ON b.id = f.bank_id
    JOIN projects p ON p.id = f.project_id JOIN companies d ON d.id = p.company_id
    WHERE f.project_id = @project::uuid AND d.is_demo = @demo AND b.is_demo = @demo
      AND f.retired_at IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM bank_connection_corrections r WHERE r.facility_id = f.id AND r.status = 'pending'
      )
    ORDER BY b.name, f.id
  ''',
    {'project': project, 'demo': (opened as UserRecord).isDemo},
  );
  return bankOk({'items': rows});
}

Future<Response> _assistedDraft(
  Request request,
  AppDatabase db,
  String project,
) async {
  final opened = await _supportAdmin(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  if (!_isUuid(project)) {
    return jsonError(404, 'not_found', 'Объект не найден.');
  }
  final body = await bankBody(request);
  if (body == null) {
    return jsonError(400, 'validation', 'Не удалось прочитать запрос.');
  }
  final bankId = body['bankId'] is String
      ? (body['bankId'] as String).trim()
      : '';
  final bankName = body['bankName'] is String
      ? (body['bankName'] as String).trim()
      : '';
  if ((bankId.isEmpty && bankName.isEmpty) ||
      bankName.length > 200 ||
      (bankId.isNotEmpty && !_isUuid(bankId))) {
    return jsonError(
      400,
      'validation',
      'Выберите банк или укажите название банка вне iBuild.',
    );
  }
  final agreementNo = body['agreementNo'] is String
      ? (body['agreementNo'] as String).trim()
      : '';
  final agreementDate = bankDateInput(body['agreementDate']);
  if (agreementNo.isEmpty ||
      agreementNo.length > 120 ||
      agreementDate == null) {
    return jsonError(
      400,
      'validation',
      'Укажите номер договора и дату в формате ГГГГ-ММ-ДД.',
    );
  }
  final validProject = await bankRows(
    db,
    '''
    SELECT p.name FROM projects p JOIN companies d ON d.id = p.company_id
    WHERE p.id = @project::uuid AND d.is_demo = @demo
  ''',
    {'project': project, 'demo': user.isDemo},
  );
  if (validProject.isEmpty) {
    return jsonError(404, 'not_found', 'Объект не найден.');
  }
  final recipients = await _developerRecipients(db, project);
  if (recipients.isEmpty) {
    return jsonError(
      409,
      'conflict',
      'Добавьте на объект активного директора или застройщика.',
    );
  }
  if (bankId.isNotEmpty) {
    final bank = await bankRows(
      db,
      '''
      SELECT EXISTS (
        SELECT 1 FROM project_facilities f WHERE f.project_id = @project::uuid AND f.bank_id = c.id
      ) AS linked,
      EXISTS (
        SELECT 1 FROM credit_applications a WHERE a.project_id = @project::uuid AND a.bank_id = c.id
          AND a.status IN ('submitted', 'in_review', 'info_requested')
      ) AS pending
      FROM companies c JOIN bank_profiles b ON b.company_id = c.id
      WHERE c.id = @bank::uuid AND c.is_demo = @demo
    ''',
      {'project': project, 'bank': bankId, 'demo': user.isDemo},
    );
    if (bank.isEmpty) {
      return jsonError(400, 'validation', 'Выберите банк из списка.');
    }
    if (bank.first['linked'] == true || bank.first['pending'] == true) {
      return jsonError(
        409,
        'conflict',
        'У объекта уже есть связь или открытая заявка в этот банк.',
      );
    }
  }
  final id = await db.owner.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
      INSERT INTO credit_applications (
        project_id, developer_id, kind, created_by, agreement_no, agreement_date,
        target_bank_ids, suggested_bank_name, assisted
      )
      SELECT p.id, p.company_id, 'existing', @user::uuid, @number, @day::date,
             @banks::uuid[], @name, true
      FROM projects p JOIN companies d ON d.id = p.company_id
      WHERE p.id = @project::uuid AND d.is_demo = @demo
      ON CONFLICT (project_id) WHERE assisted AND status = 'draft' DO NOTHING
      RETURNING id::text
    '''),
      parameters: {
        'project': project,
        'user': user.id,
        'demo': user.isDemo,
        'number': agreementNo,
        'day': agreementDate,
        'banks': [if (bankId.isNotEmpty) bankId],
        'name': bankId.isEmpty ? bankName : '',
      },
    );
    if (rows.isEmpty) return null;
    final id = rows.first[0]! as String;
    await _event(tx, id, user.id, 'platform', 'assisted_draft');
    return id;
  });
  if (id == null) {
    return jsonError(
      409,
      'conflict',
      'Для объекта уже открыт черновик с помощью iBuild.',
    );
  }
  await _notify(
    db,
    user.id,
    recipients,
    'Черновик подтверждения кредита готов',
    'Администратор iBuild подготовил черновик для объекта «${validProject.first['name']}». '
        'Откройте раздел «Финансирование» объекта, проверьте банк и договор, добавьте документы и отправьте заявку.',
  );
  return jsonResponse(201, {'id': id});
}

Future<Response> _requestCorrection(
  Request request,
  AppDatabase db,
  String project,
) async {
  final opened = await _supportAdmin(request, db, mutating: true);
  if (opened is Response) return opened;
  final user = opened as UserRecord;
  final body = await bankBody(request);
  final facility = body?['facilityId'];
  final rawReason = body?['reason'];
  final reason = rawReason is String ? rawReason.trim() : '';
  if (!_isUuid(project) ||
      facility is! String ||
      !_isUuid(facility) ||
      reason.isEmpty ||
      reason.length > 1000) {
    return jsonError(
      400,
      'validation',
      'Выберите привязку и укажите причину до 1000 символов.',
    );
  }
  final result = await db.owner.runTx((tx) async {
    final target = await tx.execute(
      Sql.named('''
      SELECT f.bank_id::text, p.name
      FROM project_facilities f JOIN projects p ON p.id = f.project_id
      JOIN companies d ON d.id = p.company_id JOIN companies b ON b.id = f.bank_id
      WHERE f.id = @id::uuid AND p.id = @project::uuid AND f.retired_at IS NULL
        AND d.is_demo = @demo AND b.is_demo = @demo
      FOR SHARE OF f
    '''),
      parameters: {'id': facility, 'project': project, 'demo': user.isDemo},
    );
    if (target.isEmpty) return null;
    final rows = await tx.execute(
      Sql.named('''
      INSERT INTO bank_connection_corrections (facility_id, requested_by, reason)
      VALUES (@id::uuid, @user::uuid, @reason)
      ON CONFLICT (facility_id) WHERE status = 'pending' DO NOTHING
      RETURNING id::text
    '''),
      parameters: {'id': facility, 'user': user.id, 'reason': reason},
    );
    return (
      id: rows.isEmpty ? null : rows.first[0]! as String,
      bank: target.first[0]! as String,
      name: target.first[1]! as String,
    );
  });
  if (result == null) {
    return jsonError(404, 'not_found', 'Действующая привязка не найдена.');
  }
  if (result.id == null) {
    return jsonError(
      409,
      'conflict',
      'Банк уже рассматривает исправление этой привязки.',
    );
  }
  await _notify(
    db,
    user.id,
    await _bankRecipients(db, result.bank, roles: _correctionBankRoles),
    'Запрос на исправление привязки',
    'По объекту «${result.name}» поступил запрос на закрытие ошибочной привязки. Откройте раздел «Заявки на финансирование».',
  );
  return jsonResponse(201, {'id': result.id});
}

Future<Response> _decideCorrection(
  Request request,
  AppDatabase db,
  String id,
) async {
  final opened = await bankContext(
    request,
    db,
    mutating: true,
    roles: _correctionBankRoles,
  );
  if (opened is Response) return opened;
  final ctx = opened as BankCtx;
  if (!_isUuid(id)) return jsonError(404, 'not_found', 'Запрос не найден.');
  final body = await bankBody(request);
  final confirm = body?['confirm'];
  final rawNote = body?['note'];
  final note = rawNote is String ? rawNote.trim() : '';
  if (confirm is! bool || note.length > 1000 || (!confirm && note.isEmpty)) {
    return jsonError(
      400,
      'validation',
      'Выберите решение. Для отказа укажите причину.',
    );
  }
  final result = await db.owner.runTx((tx) async {
    final target = await tx.execute(
      Sql.named('''
      SELECT f.project_id::text FROM bank_connection_corrections r
      JOIN project_facilities f ON f.id = r.facility_id
      WHERE r.id = @id::uuid AND f.bank_id = @bank::uuid
    '''),
      parameters: {'id': id, 'bank': ctx.bankId},
    );
    if (target.isEmpty) {
      return (error: 'missing', project: '', name: '', requester: '');
    }
    await tx.execute(
      Sql.named('SELECT pg_advisory_xact_lock(hashtextextended(@project, 42))'),
      parameters: {'project': target.first[0]},
    );
    final rows = await tx.execute(
      Sql.named('''
      SELECT f.id::text, f.project_id::text, r.status, p.name, r.requested_by::text
      FROM bank_connection_corrections r JOIN project_facilities f ON f.id = r.facility_id
      JOIN projects p ON p.id = f.project_id
      WHERE r.id = @id::uuid AND f.bank_id = @bank::uuid
      FOR UPDATE OF r, f
    '''),
      parameters: {'id': id, 'bank': ctx.bankId},
    );
    if (rows.isEmpty) {
      return (error: 'missing', project: '', name: '', requester: '');
    }
    final [
      facility as String,
      project as String,
      status as String,
      name as String,
      requester as String,
    ] = rows.first
        .toList();
    if (status != 'pending') {
      return (
        error: 'decided',
        project: project,
        name: name,
        requester: requester,
      );
    }
    if (confirm) {
      final open = await tx.execute(
        Sql.named('''
        SELECT EXISTS (
          SELECT 1 FROM bank_tranches WHERE project_id = @project::uuid AND bank_id = @bank::uuid AND outcome IS NULL
        ) OR EXISTS (
          SELECT 1 FROM funding_requests
          WHERE project_id = @project::uuid AND status IN ('submitted', 'tech_approved', 'approved')
        )
      '''),
        parameters: {'project': project, 'bank': ctx.bankId},
      );
      if (open.first[0] == true) {
        return (
          error: 'open',
          project: project,
          name: name,
          requester: requester,
        );
      }
      await tx.execute(
        Sql.named(
          'UPDATE project_facilities SET retired_at = now() WHERE id = @facility::uuid',
        ),
        parameters: {'facility': facility},
      );
    }
    await tx.execute(
      Sql.named('''
      UPDATE bank_connection_corrections
      SET status = @status, decision_note = @note, decided_by = @user::uuid, decided_at = now()
      WHERE id = @id::uuid
    '''),
      parameters: {
        'id': id,
        'status': confirm ? 'confirmed' : 'declined',
        'note': note,
        'user': ctx.actor.userId,
      },
    );
    await bankAudit(
      tx,
      bankId: ctx.bankId,
      projectId: project,
      userId: ctx.actor.userId,
      actorLabel: ctx.actor.name,
      action: confirm
          ? 'connection_correction_confirmed'
          : 'connection_correction_declined',
      detail: {'correction': id, 'facility': facility},
    );
    return (error: '', project: project, name: name, requester: requester);
  });
  if (result.error == 'missing') {
    return jsonError(404, 'not_found', 'Запрос не найден.');
  }
  if (result.error == 'decided') {
    return jsonError(409, 'conflict', 'По запросу уже принято решение.');
  }
  if (result.error == 'open') {
    return jsonError(
      409,
      'conflict',
      'На объекте ещё есть незавершённые транши. Завершите их перед закрытием привязки.',
    );
  }
  await _notify(
    db,
    ctx.actor.userId,
    {
      result.requester,
      ...await _developerRecipients(db, result.project),
    }.toList(),
    'Банк ответил на запрос об исправлении привязки',
    'Объект «${result.name}». ${confirm ? 'Банк закрыл привязку. История сохранена.' : 'Банк отклонил запрос.'}',
  );
  return bankOk({'ok': true});
}
