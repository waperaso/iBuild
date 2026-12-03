import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:ibuild/models.dart';

import 'support.dart';

const _docs = [
  {'code': 'charter', 'title': 'Учредительные документы', 'hint': 'Устав', 'required': true, 'kind': 'new'},
  {'code': 'other', 'title': 'Прочие документы', 'hint': '', 'required': false, 'kind': 'both'},
];

Map<String, dynamic> _draft() => {
      'id': 'app-1',
      'kind': 'new',
      'status': 'draft',
      'project_id': 'project-1',
      'object': 'ЖК Навои',
      'developer': 'Навои Девелопмент',
      'amount': '25000000000.00',
      'term_months': 36,
      'purpose': 'Два корпуса',
      'contact_phone': '+998 90 000 00 00',
      'targets': <Map<String, dynamic>>[],
      'files': [
        {'id': 'f-1', 'code': 'charter', 'name': 'charter.pdf', 'later': false, 'created_at': '2026-12-01T10:00:00Z'},
      ],
      'events': <Map<String, dynamic>>[],
      'docs': _docs,
      'consentPreview': 'Даю согласие на передачу сведений в банк(и): — — для рассмотрения заявки.',
    };

UserProfile _bankAs(String role, {int fresh = 0}) => UserProfile(
      id: 'user-$role',
      name: 'Тест',
      login: 'a.$role',
      companyId: 'bank-1',
      companyName: 'Банк Навои',
      active: true,
      memberships: const [Membership(projectId: 'project-1', role: AppRole.observer)],
      bank: BankProfile(
        id: 'bank-1',
        name: 'Банк Навои',
        department: 'Кредитный отдел',
        role: role,
        title: role,
        branch: 'Ташкент',
        queueCount: 0,
        trancheCount: 0,
        waitingAmount: '0.00',
        applicationsNew: fresh,
      ),
    );

void _go(WidgetTester tester, String path) => GoRouter.of(tester.element(find.byType(Scaffold).first)).go(path);

void main() {
  testWidgets('the director applies to a bank only after the consent', (tester) async {
    final api = await pumpIBuild(tester, user: demoUser(AppRole.director));
    api.jsonAnswers['/api/credit-applications/app-1'] = _draft();
    api.jsonAnswers['/api/banks'] = {
      'banks': [
        {'id': 'bank-1', 'name': 'Банк Навои', 'department': '', 'accepts': true, 'note': ''},
        {'id': 'bank-2', 'name': 'Банк Закрыт', 'department': '', 'accepts': false, 'note': ''},
      ],
    };
    api.jsonAnswers['/api/credit-applications/app-1/submit'] = {
      'sent': [
        {'id': 'app-1', 'bankId': 'bank-1', 'bank': 'Банк Навои'},
      ],
    };
    _go(tester, '/financing/app-1');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('financing-draft')), findsOneWidget);
    expect(find.text('charter.pdf'), findsOneWidget);
    // A bank that does not take applications cannot be chosen.
    final closed = tester.widget<CheckboxListTile>(find.byKey(const Key('bank-pick-bank-2')));
    expect(closed.onChanged, isNull);

    await tester.tap(find.byKey(const Key('bank-pick-bank-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('«Банк Навои»'), findsOneWidget);
    final submit = find.byKey(const Key('credit-submit'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(api.jsonCalls.where((c) => c.$1.endsWith('/submit')), isEmpty);

    await tester.ensureVisible(find.byKey(const Key('credit-consent')));
    await tester.tap(find.byKey(const Key('credit-consent')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    final saved = api.jsonCalls.firstWhere((c) => c.$1 == 'PATCH /api/credit-applications/app-1');
    expect(saved.$2!['bankIds'], ['bank-1']);
    expect(saved.$2!['termMonths'], '36');
    final sent = api.jsonCalls.where((c) => c.$1 == '/api/credit-applications/app-1/submit').single;
    expect(sent.$2, {'consent': true});
    // Back on the object, on its financing tab.
    expect(api.jsonCalls.last.$1, '/api/projects/project-1/financing');
  });

  testWidgets('a bank sees new applications in its menu and approves with a basis', (tester) async {
    final api = FakeApi(user: _bankAs('specialist', fresh: 2), projects: [demoProject(AppRole.observer)]);
    api.jsonAnswers['/api/bank/applications'] = {
      'tab': 'new',
      'counts': {'new': 2, 'work': 0, 'done': 0},
      'canAnswer': true,
      'items': [
        {
          'id': 'app-9',
          'kind': 'new',
          'status': 'submitted',
          'object': 'ЖК Навои',
          'developer': 'Навои Девелопмент',
          'developer_inn': '301234567',
          'amount': '25000000000.00',
          'term_months': 36,
          'submitted_at': '2026-12-01T10:00:00Z',
        },
      ],
    };
    api.jsonAnswers['/api/bank/offer'] = {'accepts': true, 'note': '', 'canEdit': false};
    api.jsonAnswers['/api/bank/applications/app-9'] = {
      ..._draft(),
      'id': 'app-9',
      'status': 'in_review',
      'developer_inn': '301234567',
      'address': 'Ташкент',
      'canAnswer': true,
      'relationship': {'objects': 0, 'limit': '0.00', 'issued': '0.00'},
      'consent_text': 'Согласие для «Банк Навои».',
    };
    await pumpIBuildWith(tester, api);
    _go(tester, '/bank/applications');
    await tester.pumpAndSettle();

    final nav = find.byKey(const Key('nav-bank-applications'));
    expect(nav, findsOneWidget);
    expect(find.descendant(of: nav, matching: find.text('2')), findsOneWidget);
    expect(find.byKey(const Key('bank-application-app-9')), findsOneWidget);

    await tester.tap(find.byKey(const Key('bank-application-app-9')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bank-application-frame')), findsOneWidget);
    await tester.tap(find.byKey(const Key('application-approve')));
    await tester.pumpAndSettle();
    final save = tester.widget<FilledButton>(
      find.descendant(of: find.byKey(const Key('approve-save')), matching: find.byType(FilledButton)),
    );
    expect(save.onPressed, isNull, reason: 'a decision needs its basis');
    await tester.enterText(find.byKey(const Key('approve-ref')), 'КК № 41 от 02.12.2026');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('approve-save')));
    await tester.pumpAndSettle();
    final call = api.jsonCalls.firstWhere((c) => c.$1 == '/api/bank/applications/app-9/approve');
    expect(call.$2!['limit'], '25000000000');
    expect(call.$2!['ref'], 'КК № 41 от 02.12.2026');
  });
}
