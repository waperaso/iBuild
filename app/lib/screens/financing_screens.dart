import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../api.dart';
import '../download.dart';
import '../file_pick.dart';
import '../l10n.dart';
import '../money.dart';
import '../session_scope.dart';
import '../theme.dart';
import '../widgets.dart';
import 'bank/bank_ui.dart';
import 'kit.dart';

/// Financing of an object: the developer applies to banks on the platform with
/// the papers, or asks its bank to confirm a credit it already has. A bank line
/// on the object opens only from the bank's own decision.

String creditStatusLabel(Tx t, String status) => switch (status) {
      'draft' => t('Черновик', 'Draft', 'Qoralama'),
      'submitted' => t('Отправлена', 'Sent', 'Yuborildi'),
      'in_review' => t('На рассмотрении', 'Under review', 'Ko‘rib chiqilmoqda'),
      'info_requested' => t('Банк запросил документы', 'Bank asked for papers', 'Bank hujjat so‘radi'),
      'approved' => t('Одобрена', 'Approved', 'Ma’qullandi'),
      'declined' => t('Отказ', 'Declined', 'Rad etildi'),
      'withdrawn' => t('Отозвана', 'Withdrawn', 'Qaytarib olindi'),
      _ => status,
    };

String creditApplicationLabel(Tx t, Map<String, dynamic> application) {
  final status = application.s('status');
  if (application.s('kind') == 'existing' && (status == 'submitted' || status == 'in_review')) {
    return t('Ожидает подтверждения банка', 'Awaiting bank confirmation', 'Bank tasdig‘i kutilmoqda');
  }
  if (status == 'draft' && application.b('assisted')) {
    if (!application.b('bank_selected')) {
      return t('Ожидает выбора банка', 'Awaiting bank selection', 'Bank tanlanishi kutilmoqda');
    }
    return t('Ожидает отправки застройщиком', 'Awaiting submission by the developer', 'Quruvchi yuborishi kutilmoqda');
  }
  return creditStatusLabel(t, status);
}

String connectionCorrectionLabel(Tx t, String status) => switch (status) {
  'pending' => t('Ожидает решения банка', 'Awaiting bank decision', 'Bank qarori kutilmoqda'),
  'confirmed' => t('Привязка закрыта', 'Connection closed', 'Bog‘lanish yopildi'),
  'declined' => t('Банк отклонил запрос', 'Bank declined the request', 'Bank so‘rovni rad etdi'),
  _ => status,
};

StatusTone creditStatusTone(String status) => switch (status) {
      'approved' => StatusTone.good,
      'declined' => StatusTone.bad,
      'submitted' || 'in_review' || 'info_requested' => StatusTone.wait,
      _ => StatusTone.neutral,
    };

String _kindLabel(Tx t, String kind) => kind == 'existing'
    ? t('Подтверждение действующего кредита', 'Confirming an existing credit', 'Amaldagi kreditni tasdiqlash')
    : t('Новое финансирование', 'New financing', 'Yangi moliyalashtirish');

String _eventLabel(Tx t, String action) => switch (action) {
      'created' => t('Черновик создан', 'Draft created', 'Qoralama yaratildi'),
      'assisted_draft' => t('iBuild подготовил черновик', 'iBuild prepared the draft', 'iBuild qoralamani tayyorladi'),
      'submitted' => t('Заявка отправлена в банк', 'Sent to the bank', 'Bankka yuborildi'),
      'opened' => t('Банк взял заявку в работу', 'The bank took it up', 'Bank ko‘rib chiqishni boshladi'),
      'info_requested' => t('Банк запросил документы', 'The bank asked for papers', 'Bank hujjat so‘radi'),
      'file_added' => t('Застройщик добавил файл', 'The developer added a file', 'Quruvchi fayl qo‘shdi'),
      'answered' => t('Застройщик ответил', 'The developer answered', 'Quruvchi javob berdi'),
      'approved' => t('Банк одобрил', 'The bank approved', 'Bank ma’qulladi'),
      'declined' => t('Банк отказал', 'The bank declined', 'Bank rad etdi'),
      'withdrawn' => t('Застройщик отозвал заявку', 'The developer withdrew it', 'Quruvchi arizani qaytarib oldi'),
      _ => action,
    };

String _uzs(Object? raw) => moneyUzs(raw).replaceAll(' ', ' ');

// ---------------------------------------------------------------------------
// Developer: the object's financing tab

class FinancingPanel extends StatefulWidget {
  const FinancingPanel({super.key, required this.projectId});

  final String projectId;

  @override
  State<FinancingPanel> createState() => _FinancingPanelState();
}

class _FinancingPanelState extends State<FinancingPanel> {
  Map<String, dynamic>? _data;
  String? _error;
  bool _busy = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await SessionScope.of(context).api.getJson('/api/projects/${widget.projectId}/financing');
      if (!mounted) return;
      setState(() {
        _data = data;
        _error = null;
      });
    } on ApiException catch (failure) {
      if (mounted) setState(() => _error = failure.message);
    }
  }

  Future<void> _start(String kind) async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final router = GoRouter.of(context);
    String? id;
    final ok = await runAction(context, () async {
      final created = await api.postJson('/api/projects/${widget.projectId}/financing', {'kind': kind});
      id = created['id'] as String?;
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok && id != null) router.go('/financing/$id');
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    final data = _data;
    if (data == null) {
      if (_error != null) return ErrorNote(message: LocaleScope.copy(context).known(_error!));
      return const Padding(padding: EdgeInsets.all(AppSpacing.xl), child: Center(child: CircularProgressIndicator()));
    }
    final facilities = data.list('facilities');
    final applications = data.list('applications');
    return Column(
      key: const Key('financing-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(child: Text(t('Финансирование', 'Financing', 'Moliyalashtirish'), style: theme.textTheme.headlineSmall)),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Text(
          t(
            'Отправьте заявку с документами в один или несколько банков iBuild. Кредитная линия появится на объекте только после решения банка. '
                'Если кредит уже есть — попросите свой банк подтвердить его здесь.',
            'Send an application with the papers to one or several banks on iBuild. A credit line appears on the object only after the bank decides. '
                'If you already have a credit, ask your bank to confirm it here.',
            'Hujjatlar bilan arizani iBuild’dagi bir yoki bir nechta bankka yuboring. Kredit liniyasi faqat bank qaroridan keyin paydo bo‘ladi. '
                'Kredit allaqachon bo‘lsa, bankingizdan uni shu yerda tasdiqlashni so‘rang.',
          ),
          style: theme.textTheme.bodyMedium?.copyWith(color: colors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(spacing: AppSpacing.md, runSpacing: AppSpacing.sm, children: [
          PrimaryButton(
            key: const Key('financing-new'),
            label: t('Подать заявку в банк', 'Apply to a bank', 'Bankka ariza berish'),
            busy: _busy,
            onPressed: () => _start('new'),
          ),
          OutlinedButton(
            key: const Key('financing-existing'),
            onPressed: _busy ? null : () => _start('existing'),
            child: Text(t('У меня уже есть кредит', 'I already have a credit', 'Menda allaqachon kredit bor')),
          ),
        ]),
        const SizedBox(height: AppSpacing.xl),
        SectionTitle(t('Банки объекта', 'Banks of the object', 'Obyekt banklari')),
        IBuildCard(
          padding: EdgeInsets.zero,
          child: facilities.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(t('Банк ещё не подключён.', 'No bank yet.', 'Bank hali ulanmagan.'), style: theme.textTheme.bodyMedium?.copyWith(color: colors.inkMuted)),
                )
              : Column(children: [
                  for (final f in facilities)
                    TableRowBox(key: Key('facility-${f.s('bank_id')}'), children: [
                      Expanded(
                        flex: 3,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(f.s('bank'), style: theme.textTheme.titleSmall),
                          if (f.s('until').isNotEmpty)
                            Text('${t('освоить до', 'use by', 'o‘zlashtirish muddati')} ${fmtDay(f['until'])}', style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
                        ]),
                      ),
                      cellText(context, '${t('Лимит', 'Limit', 'Limit')}: ${_uzs(f['limit'])}', flex: 3),
                      cellText(context, '${t('Выдано', 'Issued', 'Berildi')}: ${_uzs(f['issued'])}', flex: 3, muted: true),
                      if (f.s('retired_at').isNotEmpty)
                        Tag(label: connectionCorrectionLabel(t, 'confirmed'), color: colors.inkMuted)
                      else if (f.b('paused'))
                        Tag(label: t('Пауза', 'Paused', 'To‘xtatilgan'), color: colors.warning),
                    ]),
                ]),
        ),
        const SizedBox(height: AppSpacing.xl),
        SectionTitle(t('Заявки', 'Applications', 'Arizalar')),
        IBuildCard(
          padding: EdgeInsets.zero,
          child: applications.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(t('Заявок пока нет.', 'No applications yet.', 'Arizalar hali yo‘q.'), style: theme.textTheme.bodyMedium?.copyWith(color: colors.inkMuted)),
                )
              : Column(children: [
                  for (final a in applications)
                    TableRowBox(
                      key: Key('application-${a.s('id')}'),
                      onTap: () => context.go('/financing/${a.s('id')}'),
                      children: [
                        Expanded(
                          flex: 4,
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(
                              a.s('bank').isNotEmpty
                                  ? a.s('bank')
                                  : (a['targets'] is List && (a['targets'] as List).isNotEmpty
                                      ? (a['targets'] as List).join(', ')
                                      : a.s('suggested_bank_name').isNotEmpty
                                          ? a.s('suggested_bank_name')
                                          : t('Банк не выбран', 'No bank chosen', 'Bank tanlanmagan')),
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(_kindLabel(t, a.s('kind')), style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
                          ]),
                        ),
                        cellText(context, a.s('amount').isEmpty ? '—' : _uzs(a['amount']), flex: 3),
                        Expanded(
                          flex: 3,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: StatusText(label: creditApplicationLabel(t, a), tone: creditStatusTone(a.s('status'))),
                          ),
                        ),
                        const Icon(Icons.chevron_right, size: 18),
                      ],
                    ),
                ]),
        ),
        if (data.list('corrections').isNotEmpty) ...[
          SectionTitle(t('Исправления привязок', 'Connection corrections', 'Bog‘lanish tuzatishlari')),
          for (final row in data.list('corrections'))
            _ConnectionCorrectionCard(data: row),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          t(
            'iBuild передаёт заявку и документы в выбранные вами банки, но не является кредитором и не принимает решений. Условия и решение определяет банк.',
            'iBuild carries the application and the papers to the banks you choose; it is not a lender and decides nothing. The bank sets the terms and decides.',
            'iBuild arizani va hujjatlarni siz tanlagan banklarga yetkazadi, lekin kreditor emas va qaror qabul qilmaydi. Shartlar va qarorni bank belgilaydi.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Developer: one application

class FinancingApplicationScreen extends StatelessWidget {
  const FinancingApplicationScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context) {
    return JsonLoader(
      path: '/api/credit-applications/$id',
      builder: (context, data, reload) =>
          data.s('status') == 'draft' ? _DraftForm(key: ValueKey('draft-$id'), data: data, reload: reload) : _SentView(data: data, reload: reload),
    );
  }
}

class _DraftForm extends StatefulWidget {
  const _DraftForm({super.key, required this.data, required this.reload});

  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_DraftForm> createState() => _DraftFormState();
}

class _DraftFormState extends State<_DraftForm> {
  late final _amount = TextEditingController(text: _plain(widget.data['amount']));
  late final _term = TextEditingController(text: widget.data.s('term_months'));
  late final _own = TextEditingController(text: _plain(widget.data['own_funds']));
  late final _ownWorks = TextEditingController(text: _plain(widget.data['own_works_percent']));
  late final _purpose = TextEditingController(text: widget.data.s('purpose'));
  late final _escrow = TextEditingController(text: widget.data.s('escrow_note'));
  late final _registry = TextEditingController(text: widget.data.s('registry_id'));
  late final _agreementNo = TextEditingController(text: widget.data.s('agreement_no'));
  late final _contactName = TextEditingController(text: widget.data.s('contact_name'));
  late final _contactPhone = TextEditingController(text: widget.data.s('contact_phone'));
  late String _agreementDate = widget.data.s('agreement_date');
  late final Set<String> _banks = {for (final b in widget.data.list('targets')) b.s('id')};
  List<Map<String, dynamic>> _catalog = const [];
  bool _catalogLoaded = false;
  String? _catalogError;
  bool _consent = false;
  bool _busy = false;

  static String _plain(Object? raw) {
    final text = '${raw ?? ''}';
    return text.endsWith('.00') ? text.substring(0, text.length - 3) : text;
  }

  String get _id => widget.data.s('id');
  bool get _existing => widget.data.s('kind') == 'existing';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadBanks());
  }

  Future<void> _loadBanks() async {
    if (!mounted) return;
    try {
      final data = await SessionScope.of(context).api.getJson('/api/banks?project=${widget.data.s('project_id')}');
      if (mounted) {
        setState(() {
          _catalog = data.list('banks');
          _catalogLoaded = true;
          _catalogError = null;
        });
      }
    } on ApiException catch (failure) {
      if (mounted) setState(() => _catalogError = failure.message);
    }
  }

  @override
  void dispose() {
    for (final c in [_amount, _term, _own, _ownWorks, _purpose, _escrow, _registry, _agreementNo, _contactName, _contactPhone]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, Object?> _fields() => {
        'bankIds': _banks.toList(),
        'amount': _amount.text.trim(),
        'termMonths': _term.text.trim(),
        'ownFunds': _own.text.trim(),
        'ownWorksPercent': _ownWorks.text.trim(),
        'purpose': _purpose.text,
        'escrowNote': _escrow.text,
        'registryId': _registry.text,
        'agreementNo': _agreementNo.text,
        'agreementDate': _agreementDate,
        'contactName': _contactName.text,
        'contactPhone': _contactPhone.text,
      };

  Future<bool> _save({bool quiet = false}) async {
    final api = SessionScope.of(context).api;
    final ok = await runAction(context, () => api.sendJson('PATCH', '/api/credit-applications/$_id', _fields()));
    if (ok && !quiet && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Tx.of(context)('Черновик сохранён', 'Draft saved', 'Qoralama saqlandi'))));
    }
    return ok;
  }

  Future<void> _upload(String code) async {
    final picked = await pickRequestFile();
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    await _save(quiet: true);
    if (!mounted) return;
    final ok = await runAction(
      context,
      () => api.uploadBytes('/api/credit-applications/$_id/files/$code?name=${Uri.encodeQueryComponent(picked.name)}', picked.bytes),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) await widget.reload();
  }

  Future<void> _remove(String fileId) async {
    final api = SessionScope.of(context).api;
    await _save(quiet: true);
    if (!mounted) return;
    if (await runAction(context, () => api.sendJson('DELETE', '/api/credit-applications/$_id/files/$fileId'))) await widget.reload();
  }

  Future<void> _delete() async {
    final api = SessionScope.of(context).api;
    final router = GoRouter.of(context);
    final project = widget.data.s('project_id');
    if (await runAction(context, () => api.sendJson('DELETE', '/api/credit-applications/$_id'))) {
      router.go('/projects/$project?tab=5');
    }
  }

  Future<void> _submit() async {
    final t = Tx.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    final api = SessionScope.of(context).api;
    setState(() => _busy = true);
    if (!await _save(quiet: true)) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (!mounted) return;
    Map<String, dynamic>? result;
    final ok = await runAction(context, () async {
      result = await api.postJson('/api/credit-applications/$_id/submit', {'consent': true});
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    final banks = [for (final s in (result?['sent'] as List? ?? const [])) '${(s as Map)['bank']}'];
    messenger.showSnackBar(SnackBar(content: Text('${t('Заявка отправлена', 'Application sent', 'Ariza yuborildi')}: ${banks.join(', ')}')));
    router.go('/projects/${widget.data.s('project_id')}?tab=5');
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    final data = widget.data;
    final files = data.list('files');
    final docs = data.list('docs');
    final selected = [for (final b in _catalog) if (_banks.contains(b.s('id'))) b.s('name')];
    final consent = data.s('consentPreview').replaceFirst(
      RegExp(r'в банк\(и\): [^—]*—'),
      'в банк(и): ${selected.isEmpty ? '—' : selected.map((b) => '«$b»').join(', ')} —',
    );
    return ScreenScroll(
      key: const Key('financing-draft'),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            style: backLinkStyle,
            onPressed: () => context.go('/projects/${data.s('project_id')}?tab=5'),
            child: Text('← ${data.s('object')}'),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        PageTitle(
          title: _existing
              ? t('Подтверждение действующего кредита', 'Confirm an existing credit', 'Amaldagi kreditni tasdiqlash')
              : t('Заявка на финансирование', 'Financing application', 'Moliyalashtirish arizasi'),
          subtitle: '${data.s('object')} · ${data.s('developer')}',
        ),
        if (data.b('assisted'))
          IBuildCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('iBuild подготовил черновик. Проверьте банк и договор, приложите документы и отправьте заявку.',
                'iBuild prepared this draft. Verify the bank and agreement, attach the documents, and submit it.',
                'iBuild qoralamani tayyorladi. Bank va shartnomani tekshiring, hujjatlarni ilova qiling va arizani yuboring.')),
            if (data.s('suggested_bank_name').isNotEmpty)
              Text('${t('Банк для подтверждения', 'Bank to confirm', 'Tasdiqlovchi bank')}: ${data.s('suggested_bank_name')}'),
          ])),
        SectionTitle(_existing ? t('Банк', 'Bank', 'Bank') : t('В какие банки', 'Which banks', 'Qaysi banklarga')),
        IBuildCard(
          child: _catalogError != null
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ErrorNote(message: LocaleScope.copy(context).known(_catalogError!)),
                  TextButton(onPressed: _loadBanks, child: Text(t('Повторить', 'Retry', 'Takrorlash'))),
                ])
              : !_catalogLoaded
                  ? Text(t('Загружаем банки…', 'Loading banks…', 'Banklar yuklanmoqda…'))
                  : _catalog.isEmpty
                      ? Text(t('Банки ещё не зарегистрированы в iBuild.', 'No banks are registered on iBuild yet.', 'Hali iBuild tizimida bank yo‘q.'))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final b in _catalog)
                    CheckboxListTile(
                      key: Key('bank-pick-${b.s('id')}'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _banks.contains(b.s('id')),
                      onChanged: !b.b('accepts') || b.b('linked') || b.b('pending')
                          ? null
                          : (value) => setState(() {
                                if (value == true) {
                                  if (_existing) _banks.clear();
                                  _banks.add(b.s('id'));
                                } else {
                                  _banks.remove(b.s('id'));
                                }
                              }),
                      title: Text(b.s('name')),
                      subtitle: Text(
                        [
                          if (b.s('department').isNotEmpty) b.s('department'),
                          if (b.b('linked'))
                            t('уже финансирует этот объект', 'already finances this object', 'bu obyektni allaqachon moliyalashtirmoqda')
                          else if (b.b('pending'))
                            t('заявка уже на рассмотрении', 'an application is already under review', 'ariza allaqachon ko‘rib chiqilmoqda')
                          else if (!b.b('accepts'))
                            t('сейчас не принимает заявки', 'not taking applications now', 'hozir ariza qabul qilmaydi'),
                          if (b.s('note').isNotEmpty) b.s('note'),
                        ].join(' · '),
                      ),
                    ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    _existing
                        ? t('Банк получит запрос и подтвердит кредит и лимит по своим данным.', 'The bank gets the request and confirms the credit and limit from its own records.',
                            'Bank so‘rovni oladi va kredit hamda limitni o‘z ma’lumotlari bo‘yicha tasdiqlaydi.')
                        : t('Каждый банк получит свою копию заявки и не увидит, в какие ещё банки вы обратились.', 'Each bank gets its own copy and does not see which other banks you chose.',
                            'Har bir bank o‘z nusxasini oladi va siz yana qaysi banklarga murojaat qilganingizni ko‘rmaydi.'),
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted),
                  ),
                ]),
        ),
        SectionTitle(t('Условия', 'Terms', 'Shartlar')),
        IBuildCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_existing) ...[
              FieldGrid(children: [
                TextField(key: const Key('credit-agreement-no'), controller: _agreementNo, decoration: InputDecoration(labelText: t('Номер кредитного договора', 'Credit agreement number', 'Kredit shartnomasi raqami'))),
                OutlinedButton(
                  key: const Key('credit-agreement-date'),
                  onPressed: () async {
                    final day = await pickDay(context, initial: _agreementDate, first: DateTime(2015));
                    if (day != null) setState(() => _agreementDate = day);
                  },
                  child: Text(_agreementDate.isEmpty ? t('Дата договора', 'Agreement date', 'Shartnoma sanasi') : fmtDay(_agreementDate)),
                ),
              ]),
              const SizedBox(height: AppSpacing.md),
              TextField(key: const Key('credit-amount'), controller: _amount, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: t('Сумма кредита по договору, UZS', 'Credit amount, UZS', 'Kredit summasi, UZS'))),
            ] else ...[
              FieldGrid(children: [
                TextField(key: const Key('credit-amount'), controller: _amount, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: t('Сумма кредита, UZS', 'Credit amount, UZS', 'Kredit summasi, UZS'))),
                TextField(key: const Key('credit-term'), controller: _term, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: t('Срок, месяцев', 'Term, months', 'Muddat, oy'))),
              ]),
              const SizedBox(height: AppSpacing.md),
              FieldGrid(children: [
                TextField(key: const Key('credit-own'), controller: _own, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: t('Собственные средства, UZS', 'Own funds, UZS', 'O‘z mablag‘i, UZS'))),
                TextField(
                  key: const Key('credit-own-works'),
                  controller: _ownWorks,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: t('Выполнено за свои средства, %', 'Built with own funds, %', 'O‘z mablag‘i hisobiga bajarilgan, %'),
                    helperText: t('УП-11: кредитная линия — после 30% работ', 'Decree UP-11: credit line after 30% of works', 'PF-11: kredit liniyasi — 30% ishdan keyin'),
                  ),
                ),
              ]),
              const SizedBox(height: AppSpacing.md),
              TextField(key: const Key('credit-purpose'), controller: _purpose, maxLines: 3, decoration: InputDecoration(labelText: t('Цель кредита', 'Purpose', 'Kredit maqsadi'))),
              const SizedBox(height: AppSpacing.md),
              FieldGrid(children: [
                TextField(key: const Key('credit-escrow'), controller: _escrow, decoration: InputDecoration(labelText: t('Эскроу-счёт: банк и номер (если есть)', 'Escrow account: bank and number (if any)', 'Eskrou hisob: bank va raqam (bo‘lsa)'))),
                TextField(key: const Key('credit-registry'), controller: _registry, decoration: InputDecoration(labelText: t('ID проекта в «Шаффоф қурилиш» / Uy-joy', 'Project ID in Shaffof qurilish / Uy-joy', '«Shaffof qurilish» / Uy-joy’dagi loyiha ID'))),
              ]),
            ],
            const SizedBox(height: AppSpacing.md),
            FieldGrid(children: [
              TextField(key: const Key('credit-contact-name'), controller: _contactName, decoration: InputDecoration(labelText: t('Контактное лицо', 'Contact person', 'Aloqa uchun shaxs'))),
              TextField(key: const Key('credit-contact-phone'), controller: _contactPhone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: t('Телефон для банка', 'Phone for the bank', 'Bank uchun telefon'))),
            ]),
          ]),
        ),
        SectionTitle(t('Документы', 'Papers', 'Hujjatlar')),
        _DocsCard(
          docs: docs,
          files: files,
          busy: _busy,
          canAdd: true,
          canRemove: (_) => true,
          onAdd: _upload,
          onRemove: _remove,
          openPath: (fileId) => '/api/credit-applications/$_id/files/$fileId',
        ),
        SectionTitle(t('Согласие', 'Consent', 'Rozilik')),
        IBuildCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(consent, style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.sm),
            CheckboxListTile(
              key: const Key('credit-consent'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _consent,
              onChanged: (value) => setState(() => _consent = value == true),
              title: Text(t('Согласен и подтверждаю полномочия', 'I agree and confirm my authority', 'Roziman va vakolatimni tasdiqlayman')),
            ),
            Text(
              t(
                'Согласие сохраняется отдельно для каждого банка с датой и вашим именем. Подписание через E-IMZO банк может запросить отдельно.',
                'The consent is kept for each bank with the date and your name. The bank may ask for an E-IMZO signature separately.',
                'Rozilik har bir bank uchun sana va ismingiz bilan saqlanadi. Bank E-IMZO imzosini alohida so‘rashi mumkin.',
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted),
            ),
          ]),
        ),
        const SizedBox(height: AppSpacing.xl),
        Wrap(spacing: AppSpacing.md, runSpacing: AppSpacing.sm, children: [
          PrimaryButton(
            key: const Key('credit-submit'),
            label: _banks.length > 1
                ? '${t('Отправить в банки', 'Send to banks', 'Banklarga yuborish')}: ${_banks.length}'
                : t('Отправить в банк', 'Send to the bank', 'Bankka yuborish'),
            busy: _busy,
            onPressed: _consent && _banks.isNotEmpty ? _submit : null,
          ),
          OutlinedButton(key: const Key('credit-save'), onPressed: _busy ? null : () => _save(), child: Text(t('Сохранить черновик', 'Save draft', 'Qoralamani saqlash'))),
          TextButton(key: const Key('credit-delete'), onPressed: _busy ? null : _delete, child: Text(t('Удалить черновик', 'Delete draft', 'Qoralamani o‘chirish'))),
        ]),
      ],
    );
  }
}

class _DocsCard extends StatelessWidget {
  const _DocsCard({
    required this.docs,
    required this.files,
    required this.busy,
    required this.canAdd,
    required this.canRemove,
    required this.onAdd,
    required this.onRemove,
    required this.openPath,
  });

  final List<Map<String, dynamic>> docs;
  final List<Map<String, dynamic>> files;
  final bool busy;
  final bool canAdd;
  final bool Function(Map<String, dynamic> file) canRemove;
  final Future<void> Function(String code)? onAdd;
  final Future<void> Function(String fileId)? onRemove;
  final String Function(String fileId) openPath;

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    return IBuildCard(
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (final doc in docs)
          Builder(builder: (context) {
            final mine = [for (final f in files) if (f.s('code') == doc.s('code')) f];
            final missing = doc.b('required') && mine.isEmpty;
            return Padding(
              key: Key('doc-${doc.s('code')}'),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        '${doc.s('title')}${doc.b('required') ? ' · ${t('обязательно', 'required', 'majburiy')}' : ''}',
                        style: theme.textTheme.titleSmall,
                      ),
                      if (doc.s('hint').isNotEmpty) Text(doc.s('hint'), style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
                    ]),
                  ),
                  if (missing) Tag(label: t('нужен файл', 'file needed', 'fayl kerak'), color: colors.warning)
                  else if (mine.isNotEmpty) Tag(label: t('приложен', 'attached', 'ilova qilingan'), color: colors.success),
                  if (canAdd && onAdd != null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    TextButton(
                      key: Key('doc-add-${doc.s('code')}'),
                      onPressed: busy ? null : () => onAdd!(doc.s('code')),
                      child: Text(t('Добавить файл', 'Add a file', 'Fayl qo‘shish')),
                    ),
                  ],
                ]),
                for (final f in mine)
                  Row(children: [
                    const Icon(Icons.description_outlined, size: 16),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        '${f.s('name')}${f.b('later') ? ' · ${t('добавлен по запросу банка', 'added on the bank’s request', 'bank so‘rovi bo‘yicha qo‘shildi')}' : ''}',
                        style: theme.textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(key: Key('file-open-${f.s('id')}'), onPressed: () => openBankFile(openPath(f.s('id'))), child: Text(t('Открыть', 'Open', 'Ochish'))),
                    if (onRemove != null && canRemove(f))
                      IconButton(
                        key: Key('file-remove-${f.s('id')}'),
                        tooltip: t('Удалить', 'Remove', 'O‘chirish'),
                        onPressed: busy ? null : () => onRemove!(f.s('id')),
                        icon: const Icon(Icons.close, size: 16),
                      ),
                  ]),
                Divider(height: AppSpacing.md, color: colors.outline),
              ]),
            );
          }),
      ]),
    );
  }
}

class _SentView extends StatefulWidget {
  const _SentView({required this.data, required this.reload});

  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_SentView> createState() => _SentViewState();
}

class _SentViewState extends State<_SentView> {
  final _reply = TextEditingController();
  bool _busy = false;

  String get _id => widget.data.s('id');

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _upload(String code) async {
    final picked = await pickRequestFile();
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final ok = await runAction(
      context,
      () => api.uploadBytes('/api/credit-applications/$_id/files/$code?name=${Uri.encodeQueryComponent(picked.name)}', picked.bytes),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) await widget.reload();
  }

  Future<void> _remove(String fileId) async {
    final api = SessionScope.of(context).api;
    if (await runAction(context, () => api.sendJson('DELETE', '/api/credit-applications/$_id/files/$fileId'))) await widget.reload();
  }

  Future<void> _answer() async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final ok = await runAction(context, () => api.postJson('/api/credit-applications/$_id/reply', {'note': _reply.text}));
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _reply.clear();
      await widget.reload();
    }
  }

  Future<void> _withdraw() async {
    final t = Tx.of(context);
    final note = await _askText(
      context,
      title: t('Отозвать заявку?', 'Withdraw the application?', 'Arizani qaytarib olasizmi?'),
      label: t('Причина (необязательно)', 'Reason (optional)', 'Sabab (ixtiyoriy)'),
      action: t('Отозвать', 'Withdraw', 'Qaytarib olish'),
      required: false,
    );
    if (note == null || !mounted) return;
    final api = SessionScope.of(context).api;
    if (await runAction(context, () => api.postJson('/api/credit-applications/$_id/withdraw', {'note': note}))) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    final data = widget.data;
    final status = data.s('status');
    final asked = status == 'info_requested';
    final live = const {'submitted', 'in_review', 'info_requested'}.contains(status);
    final events = data.list('events');
    final lastRequest = [for (final e in events) if (e.s('action') == 'info_requested') e].lastOrNull;
    return ScreenScroll(
      key: const Key('financing-sent'),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            style: backLinkStyle,
            onPressed: () => context.go('/projects/${data.s('project_id')}?tab=5'),
            child: Text('← ${data.s('object')}'),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        PageTitle(
          title: data.s('bank'),
          subtitle: '${_kindLabel(t, data.s('kind'))} · ${data.s('object')}',
          trailing: StatusText(label: creditApplicationLabel(t, data), tone: creditStatusTone(status)),
        ),
        if (asked)
          IBuildCard(
            key: const Key('credit-info-request'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(t('Банк просит', 'The bank asks for', 'Bank so‘raydi'), style: theme.textTheme.titleSmall),
              const SizedBox(height: AppSpacing.xs),
              Text(data.s('info_request'), style: theme.textTheme.bodyLarge),
              if (lastRequest != null)
                Text('${lastRequest.s('actor')} · ${fmtTime(lastRequest['at'])}', style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
              const SizedBox(height: AppSpacing.md),
              TextField(key: const Key('credit-reply'), controller: _reply, maxLines: 3, decoration: InputDecoration(labelText: t('Ответ банку', 'Answer to the bank', 'Bankka javob'))),
              const SizedBox(height: AppSpacing.sm),
              Text(t('Файлы добавьте в нужный пункт ниже, затем ответьте.', 'Add the files to the right item below, then answer.', 'Fayllarni quyidagi bandga qo‘shing, so‘ng javob bering.'),
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
              const SizedBox(height: AppSpacing.md),
              Align(alignment: Alignment.centerLeft, child: PrimaryButton(key: const Key('credit-answer'), label: t('Ответить банку', 'Answer the bank', 'Bankka javob berish'), busy: _busy, onPressed: _answer)),
            ]),
          ),
        if (status == 'approved')
          IBuildCard(
            key: const Key('credit-approved'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${t('Одобренный лимит', 'Approved limit', 'Ma’qullangan limit')}: ${_uzs(data['approved_limit'])}', style: theme.textTheme.titleMedium),
              if (data.s('approved_until').isNotEmpty) Text('${t('Освоить до', 'Use by', 'O‘zlashtirish muddati')} ${fmtDay(data['approved_until'])}'),
              Text('${t('Основание', 'Basis', 'Asos')}: ${data.s('decision_ref')}'),
              if (data.s('decision_note').isNotEmpty) Text(data.s('decision_note'), style: theme.textTheme.bodyMedium?.copyWith(color: colors.inkMuted)),
              const SizedBox(height: AppSpacing.sm),
              Text(
                data.s('retired_at').isNotEmpty
                    ? connectionCorrectionLabel(t, 'confirmed')
                    : t('Банк появился на объекте как источник финансирования — транши по этому кредиту уходят в этот банк.', 'The bank is now a funding source of the object: tranches from this credit go to this bank.',
                        'Bank obyektda moliyalashtirish manbai sifatida paydo bo‘ldi — bu kredit bo‘yicha transhlar shu bankka boradi.'),
                style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted),
              ),
            ]),
          ),
        if (status == 'declined')
          IBuildCard(
            key: const Key('credit-declined'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('Причина отказа', 'Reason', 'Rad etish sababi'), style: theme.textTheme.titleSmall),
              Text(data.s('decision_note')),
            ]),
          ),
        SectionTitle(t('Заявка', 'Application', 'Ariza')),
        _Facts(data: data, money: _uzs),
        SectionTitle(t('Документы', 'Papers', 'Hujjatlar')),
        _DocsCard(
          docs: data.list('docs'),
          files: data.list('files'),
          busy: _busy,
          canAdd: asked,
          canRemove: (f) => asked && f.b('later') && lastRequest != null && '${f['created_at']}'.compareTo('${lastRequest['at']}') > 0,
          onAdd: asked ? _upload : null,
          onRemove: asked ? _remove : null,
          openPath: (fileId) => '/api/credit-applications/$_id/files/$fileId',
        ),
        SectionTitle(t('История', 'History', 'Tarix')),
        _History(events: events),
        if (live) ...[
          const SizedBox(height: AppSpacing.lg),
          Align(alignment: Alignment.centerLeft, child: TextButton(key: const Key('credit-withdraw'), onPressed: _withdraw, child: Text(t('Отозвать заявку', 'Withdraw', 'Arizani qaytarib olish')))),
        ],
      ],
    );
  }
}

class _Facts extends StatelessWidget {
  const _Facts({required this.data, required this.money});

  final Map<String, dynamic> data;
  final String Function(Object?) money;

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final existing = data.s('kind') == 'existing';
    final rows = <(String, String)>[
      if (existing) ...[
        (t('Кредитный договор', 'Credit agreement', 'Kredit shartnomasi'), '№ ${data.s('agreement_no')} ${t('от', 'of', '')} ${fmtDay(data['agreement_date'])}'),
        if (data.s('amount').isNotEmpty) (t('Сумма по договору', 'Amount', 'Summa'), money(data['amount'])),
      ] else ...[
        (t('Сумма', 'Amount', 'Summa'), money(data['amount'])),
        (t('Срок', 'Term', 'Muddat'), '${data.s('term_months')} ${t('мес.', 'months', 'oy')}'),
        if (data.s('own_funds').isNotEmpty) (t('Собственные средства', 'Own funds', 'O‘z mablag‘i'), money(data['own_funds'])),
        if (data.s('own_works_percent').isNotEmpty) (t('Выполнено за свои средства', 'Built with own funds', 'O‘z mablag‘i hisobiga bajarilgan'), '${data.s('own_works_percent')} %'),
        (t('Цель', 'Purpose', 'Maqsad'), data.s('purpose')),
        if (data.s('escrow_note').isNotEmpty) (t('Эскроу', 'Escrow', 'Eskrou'), data.s('escrow_note')),
        if (data.s('registry_id').isNotEmpty) (t('ID в «Шаффоф қурилиш» / Uy-joy', 'Shaffof qurilish / Uy-joy ID', 'Shaffof qurilish / Uy-joy ID'), data.s('registry_id')),
      ],
      (t('Контакт', 'Contact', 'Aloqa'), [data.s('contact_name'), data.s('contact_phone')].where((s) => s.isNotEmpty).join(' · ')),
      if (data.s('submitted_at').isNotEmpty) (t('Отправлена', 'Sent', 'Yuborildi'), fmtTime(data['submitted_at'])),
      if (data.s('consent_at').isNotEmpty) (t('Согласие', 'Consent', 'Rozilik'), '${data.s('consent_by')} · ${fmtTime(data['consent_at'])} · ${data.s('consent_version')}'),
    ];
    return IBuildCard(
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (final (label, value) in rows)
          TableRowBox(children: [cellText(context, label, flex: 2, muted: true), cellText(context, value.isEmpty ? '—' : value, flex: 4)]),
      ]),
    );
  }
}

class _History extends StatelessWidget {
  const _History({required this.events});

  final List<Map<String, dynamic>> events;

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    return IBuildCard(
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (final e in events)
          TableRowBox(children: [
            SizedBox(width: 130, child: Text(fmtTime(e['at']), style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${_eventLabel(t, e.s('action'))}${e.s('actor').isEmpty ? '' : ' · ${e.s('actor')}'}', style: theme.textTheme.bodyMedium),
                if (e.s('note').isNotEmpty) Text(e.s('note'), style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
              ]),
            ),
          ]),
      ]),
    );
  }
}

Future<String?> _askText(
  BuildContext context, {
  required String title,
  required String label,
  required String action,
  bool required = true,
  String? body,
}) {
  final controller = TextEditingController();
  return showPlainDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: dialogFieldWidth(context),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (body != null) ...[Text(body), const SizedBox(height: AppSpacing.md)],
            TextField(key: const Key('ask-text'), controller: controller, maxLines: 4, autofocus: true, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: label)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(Tx.of(context)('Отмена', 'Cancel', 'Bekor qilish'))),
          PrimaryButton(
            key: const Key('ask-text-ok'),
            label: action,
            onPressed: required && controller.text.trim().isEmpty ? null : () => Navigator.of(dialogContext).pop(controller.text.trim()),
          ),
        ],
      ),
    ),
  ).whenComplete(controller.dispose);
}

// ---------------------------------------------------------------------------
// Bank: incoming applications

class BankApplicationsScreen extends StatefulWidget {
  const BankApplicationsScreen({super.key});

  @override
  State<BankApplicationsScreen> createState() => _BankApplicationsScreenState();
}

class _BankApplicationsScreenState extends State<BankApplicationsScreen> {
  String _tab = 'new';

  @override
  Widget build(BuildContext context) {
    return JsonLoader(
      path: '/api/bank/applications?tab=$_tab',
      builder: (context, data, reload) {
        final t = Tx.of(context);
        final theme = Theme.of(context);
        final colors = context.colors;
        final counts = data.obj('counts');
        final items = data.list('items');
        final corrections = data.list('corrections');
        return ScreenScroll(
          key: const Key('bank-applications-frame'),
          children: [
            PageTitle(
              title: t('Заявки на финансирование', 'Financing applications', 'Moliyalashtirish arizalari'),
              subtitle: t('Новые клиенты и подтверждение действующих кредитов. Лимит на объекте открывается только вашим решением.',
                  'New clients and confirmations of existing credits. A limit on an object opens only by your decision.',
                  'Yangi mijozlar va amaldagi kreditlarni tasdiqlash. Obyektdagi limit faqat sizning qaroringiz bilan ochiladi.'),
            ),
            const _OfferCard(),
            const SizedBox(height: AppSpacing.lg),
            FilterChips(
              keyPrefix: 'applications-tab',
              value: _tab,
              onChanged: (value) => setState(() => _tab = value),
              options: [
                ('new', '${t('Новые', 'New', 'Yangi')} ${counts.i('new')}'),
                ('work', '${t('В работе', 'In progress', 'Jarayonda')} ${counts.i('work')}'),
                ('done', '${t('Решённые', 'Decided', 'Hal qilingan')} ${counts.i('done')}'),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (corrections.isNotEmpty) ...[
              SectionTitle(t('Исправления привязок', 'Connection corrections', 'Bog‘lanish tuzatishlari')),
              for (final row in corrections)
                _ConnectionCorrectionCard(
                  data: row,
                  onDecided: row.s('status') == 'pending' && data.b('canDecideCorrections') ? reload : null,
                ),
            ],
            if (items.isEmpty)
              EmptyState(
                title: t('Заявок нет', 'No applications', 'Arizalar yo‘q'),
                body: t('Здесь появятся заявки застройщиков, выбравших ваш банк.', 'Applications of developers who chose your bank appear here.', 'Bankingizni tanlagan quruvchilarning arizalari shu yerda ko‘rinadi.'),
              )
            else
              IBuildCard(
                padding: EdgeInsets.zero,
                child: Column(key: const Key('applications-list'), children: [
                  TableRowBox(header: true, children: [
                    cellText(context, t('Объект и застройщик', 'Object and developer', 'Obyekt va quruvchi'), flex: 4, bold: true),
                    cellText(context, t('Сумма', 'Amount', 'Summa'), flex: 2, bold: true),
                    cellText(context, t('Срок', 'Term', 'Muddat'), bold: true),
                    cellText(context, t('Статус', 'Status', 'Holat'), flex: 2, bold: true),
                    cellText(context, t('Получена', 'Received', 'Olingan'), flex: 2, bold: true),
                  ]),
                  for (final a in items)
                    TableRowBox(
                      key: Key('bank-application-${a.s('id')}'),
                      onTap: () => context.go('/bank/applications/${a.s('id')}'),
                      children: [
                        Expanded(
                          flex: 4,
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(a.s('object'), style: theme.textTheme.titleSmall),
                            Text('${a.s('developer')} · ${t('ИНН', 'TIN', 'STIR')} ${a.s('developer_inn')}', style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
                            if (a.s('kind') == 'existing')
                              Text('${t('Подтвердить кредит', 'Confirm credit', 'Kreditni tasdiqlash')} № ${a.s('agreement_no')}', style: theme.textTheme.bodySmall?.copyWith(color: bankBlue(context))),
                          ]),
                        ),
                        cellText(context, a.s('amount').isEmpty ? '—' : '${bankAmount(context, a['amount'])} ${bankUnit(context)}', flex: 2),
                        cellText(context, a.s('term_months').isEmpty ? '—' : '${a.s('term_months')} ${t('мес.', 'mo', 'oy')}'),
                        Expanded(flex: 2, child: Align(alignment: Alignment.centerLeft, child: StatusText(label: creditApplicationLabel(t, a), tone: creditStatusTone(a.s('status'))))),
                        cellText(context, fmtTime(a['submitted_at']), flex: 2, muted: true),
                      ],
                    ),
                ]),
              ),
          ],
        );
      },
    );
  }
}

class _ConnectionCorrectionCard extends StatelessWidget {
  const _ConnectionCorrectionCard({required this.data, this.onDecided});

  final Map<String, dynamic> data;
  final VoidCallback? onDecided;

  Future<void> _decide(BuildContext context, bool confirm) async {
    final decided = await showPlainDialog<bool>(
      context: context,
      builder: (_) => _CorrectionDecisionDialog(id: data.s('id'), confirm: confirm),
    );
    if (decided == true && context.mounted) onDecided?.call();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    return IBuildCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${data.s('object')} · ${data.s('bank')}', style: Theme.of(context).textTheme.titleSmall),
      Text(data.s('reason')),
      Text(connectionCorrectionLabel(t, data.s('status'))),
      if (data.s('decision_note').isNotEmpty) Text(data.s('decision_note')),
      if (onDecided != null)
        Wrap(spacing: AppSpacing.sm, children: [
          TextButton(onPressed: () => _decide(context, false),
            child: Text(t('Отклонить запрос', 'Decline request', 'So‘rovni rad etish'))),
          TextButton(onPressed: () => _decide(context, true),
            child: Text(t('Закрыть привязку', 'Close connection', 'Bog‘lanishni yopish'))),
        ]),
    ]));
  }
}

class _CorrectionDecisionDialog extends StatefulWidget {
  const _CorrectionDecisionDialog({required this.id, required this.confirm});

  final String id;
  final bool confirm;

  @override
  State<_CorrectionDecisionDialog> createState() => _CorrectionDecisionDialogState();
}

class _CorrectionDecisionDialogState extends State<_CorrectionDecisionDialog> {
  String _note = '';
  bool _busy = false;

  Future<void> _send() async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final ok = await runAction(context, () => api.postJson(
      '/api/bank/connection-corrections/${widget.id}/decision',
      {'confirm': widget.confirm, 'note': _note},
    ));
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    return AlertDialog(
      title: Text(widget.confirm
        ? t('Закрыть привязку для новых траншей?', 'Close this connection for new tranches?', 'Yangi transhlar uchun bog‘lanish yopilsinmi?')
        : t('Отклонить запрос?', 'Decline the request?', 'So‘rov rad etilsinmi?')),
      content: SizedBox(width: 440, child: TextField(
        decoration: InputDecoration(labelText: widget.confirm
          ? t('Комментарий (необязательно)', 'Comment (optional)', 'Izoh (ixtiyoriy)')
          : t('Причина отказа', 'Reason for declining', 'Rad etish sababi')),
        enabled: !_busy,
        maxLength: 1000,
        maxLines: 3,
        onChanged: (value) => setState(() => _note = value.trim()),
      )),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: Text(MaterialLocalizations.of(context).cancelButtonLabel)),
        FilledButton(onPressed: _busy || (!widget.confirm && _note.isEmpty) ? null : _send,
          child: Text(t('Подтвердить решение', 'Confirm decision', 'Qarorni tasdiqlash'))),
      ],
    );
  }
}

class _OfferCard extends StatefulWidget {
  const _OfferCard();

  @override
  State<_OfferCard> createState() => _OfferCardState();
}

class _OfferCardState extends State<_OfferCard> {
  Map<String, dynamic>? _data;
  final _note = TextEditingController();
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await SessionScope.of(context).api.getJson('/api/bank/offer');
      if (!mounted) return;
      setState(() {
        _data = data;
        _note.text = data.s('note');
      });
    } on ApiException catch (_) {}
  }

  Future<void> _save(bool accepts) async {
    final api = SessionScope.of(context).api;
    if (await runAction(context, () => api.postJson('/api/bank/offer', {'accepts': accepts, 'note': _note.text}))) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) return const SizedBox.shrink();
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    final accepts = data.b('accepts');
    return IBuildCard(
      key: const Key('bank-offer'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          BankDot(color: accepts ? colors.success : colors.inkMuted),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              accepts
                  ? t('Банк принимает заявки через iBuild', 'The bank takes applications on iBuild', 'Bank iBuild orqali ariza qabul qiladi')
                  : t('Приём заявок закрыт', 'Not taking applications', 'Ariza qabul qilish yopiq'),
              style: theme.textTheme.titleSmall,
            ),
          ),
          if (data.b('canEdit'))
            Switch(key: const Key('bank-offer-accepts'), value: accepts, onChanged: (value) => _save(value)),
        ]),
        if (data.b('canEdit')) ...[
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('bank-offer-note'),
            controller: _note,
            decoration: InputDecoration(
              labelText: t('Что видят застройщики в каталоге', 'What developers see in the catalog', 'Quruvchilar katalogda nimani ko‘radi'),
              suffixIcon: IconButton(icon: const Icon(Icons.check), onPressed: () => _save(accepts)),
            ),
          ),
        ] else if (data.s('note').isNotEmpty)
          Text(data.s('note'), style: theme.textTheme.bodySmall?.copyWith(color: colors.inkMuted)),
      ]),
    );
  }
}

class BankApplicationScreen extends StatelessWidget {
  const BankApplicationScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context) {
    return JsonLoader(
      path: '/api/bank/applications/$id',
      builder: (context, data, reload) => _BankApplicationBody(data: data, reload: reload),
    );
  }
}

class _BankApplicationBody extends StatefulWidget {
  const _BankApplicationBody({required this.data, required this.reload});

  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_BankApplicationBody> createState() => _BankApplicationBodyState();
}

class _BankApplicationBodyState extends State<_BankApplicationBody> {
  Map<String, dynamic> get data => widget.data;
  Future<void> Function() get reload => widget.reload;

  String get _id => data.s('id');

  @override
  void initState() {
    super.initState();
    // Opening a new application takes it into work: the menu's counter drops.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) SessionScope.of(context).refreshUser();
    });
  }

  Future<void> _requestInfo(BuildContext context) async {
    final t = Tx.of(context);
    final api = SessionScope.of(context).api;
    final note = await _askText(
      context,
      title: t('Запросить документы', 'Ask for papers', 'Hujjat so‘rash'),
      label: t('Что нужно от застройщика', 'What the developer must send', 'Quruvchidan nima kerak'),
      action: t('Отправить запрос', 'Send the request', 'So‘rov yuborish'),
    );
    if (note == null || !context.mounted) return;
    if (await runAction(context, () => api.postJson('/api/bank/applications/$_id/request-info', {'note': note}))) await reload();
  }

  Future<void> _decline(BuildContext context) async {
    final t = Tx.of(context);
    final api = SessionScope.of(context).api;
    final note = await _askText(
      context,
      title: t('Отказать по заявке', 'Decline the application', 'Arizani rad etish'),
      label: t('Причина — застройщик её увидит', 'Reason — the developer will see it', 'Sabab — quruvchi uni ko‘radi'),
      action: t('Отказать', 'Decline', 'Rad etish'),
    );
    if (note == null || !context.mounted) return;
    if (await runAction(context, () => api.postJson('/api/bank/applications/$_id/decline', {'note': note}))) await reload();
  }

  Future<void> _approve(BuildContext context) async {
    final done = await showPlainDialog<bool>(context: context, builder: (_) => _ApproveDialog(data: data));
    if (done == true) await reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final theme = Theme.of(context);
    final colors = context.colors;
    final status = data.s('status');
    final live = const {'submitted', 'in_review', 'info_requested'}.contains(status);
    final canAnswer = data.b('canAnswer') && live;
    final relation = data.obj('relationship');
    final existing = data.s('kind') == 'existing';
    String money(Object? raw) => '${bankAmount(context, raw)} ${bankUnit(context)}';
    return ScreenScroll(
      key: const Key('bank-application-frame'),
      children: [
        TextButton.icon(
          style: backLinkStyle,
          onPressed: () => context.go('/bank/applications'),
          icon: const Icon(Icons.arrow_back, size: 16),
          label: Text(t('Заявки', 'Applications', 'Arizalar')),
        ),
        const SizedBox(height: AppSpacing.md),
        PageTitle(
          title: data.s('object'),
          subtitle: '${data.s('developer')} · ${t('ИНН', 'TIN', 'STIR')} ${data.s('developer_inn')} · ${data.s('address')}',
          trailing: StatusText(label: creditApplicationLabel(t, data), tone: creditStatusTone(status)),
        ),
        KpiRow(children: [
          Kpi(label: existing ? t('Кредит по договору', 'Credit per agreement', 'Shartnoma bo‘yicha kredit') : t('Запрошено', 'Requested', 'So‘ralgan'), value: data.s('amount').isEmpty ? '—' : money(data['amount'])),
          if (!existing) Kpi(label: t('Срок', 'Term', 'Muddat'), value: '${data.s('term_months')} ${t('мес.', 'months', 'oy')}'),
          if (!existing && data.s('own_funds').isNotEmpty) Kpi(label: t('Свои средства', 'Own funds', 'O‘z mablag‘i'), value: money(data['own_funds'])),
          Kpi(
            label: t('Уже в банке', 'Already with the bank', 'Bankda allaqachon'),
            value: '${relation.i('objects')} ${t('об.', 'obj.', 'ob.')}',
            hint: '${t('лимит', 'limit', 'limit')} ${money(relation['limit'])}',
          ),
        ]),
        if (status == 'info_requested')
          IBuildCard(
            child: Text('${t('Ждём от застройщика', 'Waiting for the developer', 'Quruvchidan kutilmoqda')}: ${data.s('info_request')}', style: theme.textTheme.bodyMedium?.copyWith(color: colors.warning)),
          ),
        if (canAnswer) ...[
          const SizedBox(height: AppSpacing.md),
          Wrap(spacing: AppSpacing.md, runSpacing: AppSpacing.sm, children: [
            PrimaryButton(key: const Key('application-approve'), label: existing ? t('Подтвердить и подключить объект', 'Confirm and connect the object', 'Tasdiqlash va obyektni ulash') : t('Одобрить и открыть лимит', 'Approve and open a limit', 'Ma’qullash va limit ochish'), onPressed: () => _approve(context)),
            if (status != 'info_requested')
              OutlinedButton(key: const Key('application-request-info'), onPressed: () => _requestInfo(context), child: Text(t('Запросить документы', 'Ask for papers', 'Hujjat so‘rash'))),
            TextButton(key: const Key('application-decline'), onPressed: () => _decline(context), child: Text(t('Отказать', 'Decline', 'Rad etish'))),
          ]),
        ],
        if (status == 'approved')
          IBuildCard(
            child: Text(
              '${t('Одобрено', 'Approved', 'Ma’qullandi')}: ${money(data['approved_limit'])}${data.s('approved_until').isEmpty ? '' : ' · ${t('до', 'until', 'gacha')} ${fmtDay(data['approved_until'])}'} · ${data.s('decision_ref')} · ${data.s('decided_by')}',
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.success),
            ),
          ),
        if (status == 'declined')
          IBuildCard(child: Text('${t('Отказ', 'Declined', 'Rad etildi')}: ${data.s('decision_note')} · ${data.s('decided_by')}', style: theme.textTheme.bodyMedium?.copyWith(color: colors.danger))),
        SectionTitle(t('Заявка', 'Application', 'Ariza')),
        _Facts(data: data, money: money),
        SectionTitle(t('Документы', 'Papers', 'Hujjatlar')),
        _DocsCard(
          docs: data.list('docs'),
          files: data.list('files'),
          busy: false,
          canAdd: false,
          canRemove: (_) => false,
          onAdd: null,
          onRemove: null,
          openPath: (fileId) => '/api/bank/applications/$_id/files/$fileId',
        ),
        SectionTitle(t('Согласие застройщика', 'Developer’s consent', 'Quruvchi roziligi')),
        IBuildCard(child: Text(data.s('consent_text'), style: theme.textTheme.bodySmall)),
        SectionTitle(t('История', 'History', 'Tarix')),
        _History(events: data.list('events')),
      ],
    );
  }
}

class _ApproveDialog extends StatefulWidget {
  const _ApproveDialog({required this.data});

  final Map<String, dynamic> data;

  @override
  State<_ApproveDialog> createState() => _ApproveDialogState();
}

class _ApproveDialogState extends State<_ApproveDialog> {
  late final _limit = TextEditingController(text: () {
    final raw = widget.data.s('amount');
    return raw.endsWith('.00') ? raw.substring(0, raw.length - 3) : raw;
  }());
  final _ref = TextEditingController();
  final _note = TextEditingController();
  String _until = '';
  bool _busy = false;

  @override
  void dispose() {
    _limit.dispose();
    _ref.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final navigator = Navigator.of(context);
    final ok = await runAction(
      context,
      () => api.postJson('/api/bank/applications/${widget.data.s('id')}/approve', {
        'limit': _limit.text.trim(),
        'until': _until,
        'ref': _ref.text.trim(),
        'note': _note.text.trim(),
      }),
    );
    if (!mounted) return;
    if (ok) {
      navigator.pop(true);
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tx.of(context);
    final existing = widget.data.s('kind') == 'existing';
    return AlertDialog(
      title: Text(existing ? t('Подтвердить кредит', 'Confirm the credit', 'Kreditni tasdiqlash') : t('Одобрить финансирование', 'Approve financing', 'Moliyalashtirishni ma’qullash')),
      content: SizedBox(
        width: dialogFieldWidth(context),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            key: const Key('approve-limit'),
            controller: _limit,
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: t('Лимит на объект, UZS', 'Limit for the object, UZS', 'Obyekt limiti, UZS'), helperText: moneyUzs(_limit.text.replaceAll(' ', '')).replaceAll(' ', ' ')),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const Key('approve-ref'),
            controller: _ref,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: existing ? t('Кредитный договор: номер и дата', 'Credit agreement: number and date', 'Kredit shartnomasi: raqam va sana') : t('Решение кредитного комитета: номер и дата', 'Credit committee decision: number and date', 'Kredit qo‘mitasi qarori: raqam va sana'),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton(
            key: const Key('approve-until'),
            onPressed: () async {
              final day = await pickDay(context, initial: _until, first: DateTime.now());
              if (day != null) setState(() => _until = day);
            },
            child: Text(_until.isEmpty ? t('Срок освоения (необязательно)', 'Use by (optional)', 'O‘zlashtirish muddati (ixtiyoriy)') : '${t('Освоить до', 'Use by', 'O‘zlashtirish muddati')} ${fmtDay(_until)}'),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(key: const Key('approve-note'), controller: _note, maxLines: 2, decoration: InputDecoration(labelText: t('Комментарий застройщику', 'Note to the developer', 'Quruvchiga izoh'))),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: Text(t('Отмена', 'Cancel', 'Bekor qilish'))),
        PrimaryButton(
          key: const Key('approve-save'),
          label: existing ? t('Подтвердить', 'Confirm', 'Tasdiqlash') : t('Одобрить', 'Approve', 'Ma’qullash'),
          busy: _busy,
          onPressed: _limit.text.trim().isEmpty || _ref.text.trim().isEmpty ? null : _save,
        ),
      ],
    );
  }
}
