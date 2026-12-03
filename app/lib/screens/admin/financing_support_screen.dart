import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../session_scope.dart';
import '../../theme.dart';
import '../../widgets.dart';
import '../financing_screens.dart'
    show connectionCorrectionLabel, creditApplicationLabel;
import '../kit.dart';

class AdminFinancingSupportScreen extends StatefulWidget {
  const AdminFinancingSupportScreen({super.key});

  @override
  State<AdminFinancingSupportScreen> createState() =>
      _AdminFinancingSupportScreenState();
}

class _AdminFinancingSupportScreenState
    extends State<AdminFinancingSupportScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) => JsonLoader(
    path: '/api/admin/financing?q=${Uri.encodeQueryComponent(_query)}',
    builder: (context, data, reload) {
      final t = Tx.of(context);
      final applications = data.list('applications');
      final corrections = data.list('corrections');
      final projects = data.list('projects');
      return ScreenScroll(
        children: [
          PageTitle(
            title: t(
              'Сопровождение финансирования',
              'Financing support',
              'Moliyalashtirishga ko‘mak',
            ),
          ),
          TextField(
            key: const Key('financing-support-search'),
            onSubmitted: (value) => setState(() => _query = value.trim()),
            decoration: InputDecoration(
              labelText: t(
                'Объект, застройщик или ИНН',
                'Project, developer or tax ID',
                'Obyekt, quruvchi yoki STIR',
              ),
              prefixIcon: const Icon(Icons.search),
            ),
          ),
          SectionTitle(t('Объекты', 'Projects', 'Obyektlar')),
          if (projects.isEmpty)
            Text(
              t(
                'Объекты не найдены.',
                'No projects found.',
                'Obyektlar topilmadi.',
              ),
            ),
          for (final project in projects)
            IBuildCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    project.s('name'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(project.s('developer')),
                  Wrap(
                    spacing: AppSpacing.sm,
                    children: [
                      TextButton(
                        key: Key('assist-${project.s('id')}'),
                        onPressed: () async {
                          final saved = await showPlainDialog<bool>(
                            context: context,
                            builder: (_) => _AssistedDraftDialog(
                              project: project,
                              banks: data.list('banks'),
                            ),
                          );
                          if (saved == true && context.mounted) reload();
                        },
                        child: Text(
                          t(
                            'Помочь подключить действующий кредит',
                            'Help connect an existing credit',
                            'Amaldagi kreditni ulashga yordam berish',
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final saved = await showPlainDialog<bool>(
                            context: context,
                            builder: (_) => _CorrectionDialog(project: project),
                          );
                          if (saved == true && context.mounted) reload();
                        },
                        child: Text(
                          t(
                            'Запросить исправление привязки',
                            'Request a connection correction',
                            'Bog‘lanishni tuzatishni so‘rash',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (applications.isNotEmpty) ...[
            SectionTitle(
              t(
                'Заявки в сопровождении',
                'Assisted applications',
                'Ko‘makdagi arizalar',
              ),
            ),
            IBuildCard(
              child: Column(
                children: [
                  for (final row in applications)
                    ListTile(
                      title: Text(row.s('object')),
                      subtitle: Text(row.s('bank')),
                      trailing: Text(creditApplicationLabel(t, row)),
                    ),
                ],
              ),
            ),
          ],
          if (corrections.isNotEmpty) ...[
            SectionTitle(
              t(
                'Исправления привязок',
                'Connection corrections',
                'Bog‘lanish tuzatishlari',
              ),
            ),
            IBuildCard(
              child: Column(
                children: [
                  for (final row in corrections)
                    ListTile(
                      title: Text('${row.s('object')} · ${row.s('bank')}'),
                      subtitle: Text(
                        [
                          row.s('reason'),
                          row.s('decision_note'),
                        ].where((s) => s.isNotEmpty).join('\n'),
                      ),
                      trailing: Text(
                        connectionCorrectionLabel(t, row.s('status')),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}

class _AssistedDraftDialog extends StatefulWidget {
  const _AssistedDraftDialog({required this.project, required this.banks});

  final Map<String, dynamic> project;
  final List<Map<String, dynamic>> banks;

  @override
  State<_AssistedDraftDialog> createState() => _AssistedDraftDialogState();
}

class _AssistedDraftDialogState extends State<_AssistedDraftDialog> {
  final _number = TextEditingController();
  final _date = TextEditingController();
  final _name = TextEditingController();
  String? _bank;
  bool _busy = false;

  @override
  void dispose() {
    _number.dispose();
    _date.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final ok = await runAction(
      context,
      () => api.postJson(
        '/api/admin/financing/${widget.project.s('id')}/assisted-draft',
        {
          'bankId': _bank,
          'bankName': _bank == '' ? _name.text : '',
          'agreementNo': _number.text,
          'agreementDate': _date.text.trim(),
        },
      ),
    );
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
      title: Text(
        t('Подготовить черновик', 'Prepare a draft', 'Qoralama tayyorlash'),
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.project.s('name')),
              const SizedBox(height: AppSpacing.md),
              DropdownButtonFormField<String>(
                key: const Key('assisted-bank'),
                initialValue: _bank,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: t('Банк', 'Bank', 'Bank'),
                ),
                items: [
                  for (final bank in widget.banks)
                    DropdownMenuItem(
                      value: bank.s('id'),
                      child: Text(bank.s('name')),
                    ),
                  DropdownMenuItem(
                    value: '',
                    child: Text(
                      t(
                        'Банка ещё нет в iBuild',
                        'Bank is not on iBuild yet',
                        'Bank hali iBuild tizimida yo‘q',
                      ),
                    ),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _bank = value),
              ),
              if (_bank == '') ...[
                TextField(
                  controller: _name,
                  maxLength: 200,
                  decoration: InputDecoration(
                    labelText: t('Название банка', 'Bank name', 'Bank nomi'),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.link),
                    onPressed: () async {
                      final base = Uri.base;
                      final origin =
                          base.scheme == 'http' || base.scheme == 'https'
                          ? base.origin
                          : '';
                      await Clipboard.setData(
                        ClipboardData(text: '$origin/#/register?kind=bank'),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              t(
                                'Ссылка на регистрацию скопирована',
                                'Registration link copied',
                                'Ro‘yxatdan o‘tish havolasi nusxalandi',
                              ),
                            ),
                          ),
                        );
                      }
                    },
                    label: Text(
                      t(
                        'Скопировать ссылку для банка',
                        'Copy invitation link for the bank',
                        'Bank uchun taklif havolasini nusxalash',
                      ),
                    ),
                  ),
                ),
              ],
              TextField(
                key: const Key('assisted-agreement-number'),
                controller: _number,
                maxLength: 120,
                decoration: InputDecoration(
                  labelText: t(
                    'Номер договора',
                    'Agreement number',
                    'Shartnoma raqami',
                  ),
                ),
              ),
              TextField(
                key: const Key('assisted-agreement-date'),
                controller: _date,
                keyboardType: TextInputType.datetime,
                decoration: InputDecoration(
                  labelText: t(
                    'Дата договора',
                    'Agreement date',
                    'Shartnoma sanasi',
                  ),
                  hintText: t('ГГГГ-ММ-ДД', 'YYYY-MM-DD', 'YYYY-MM-DD'),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                t(
                  'Застройщик проверит черновик, приложит документы и сам отправит их в банк.',
                  'The developer reviews the draft, adds documents and sends them to the bank.',
                  'Quruvchi qoralamani tekshiradi, hujjatlarni ilova qiladi va bankka o‘zi yuboradi.',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: _busy || _bank == null ? null : _save,
          child: Text(
            t('Создать черновик', 'Create draft', 'Qoralama yaratish'),
          ),
        ),
      ],
    );
  }
}

class _CorrectionDialog extends StatefulWidget {
  const _CorrectionDialog({required this.project});
  final Map<String, dynamic> project;

  @override
  State<_CorrectionDialog> createState() => _CorrectionDialogState();
}

class _CorrectionDialogState extends State<_CorrectionDialog> {
  String? _facility;
  String _reason = '';
  bool _busy = false;

  Future<void> _send() async {
    setState(() => _busy = true);
    final api = SessionScope.of(context).api;
    final ok = await runAction(
      context,
      () => api.postJson(
        '/api/admin/financing/${widget.project.s('id')}/corrections',
        {'facilityId': _facility, 'reason': _reason},
      ),
    );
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
      title: Text(
        t(
          'Исправить привязку банка',
          'Correct the bank connection',
          'Bank bog‘lanishini tuzatish',
        ),
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: JsonLoader(
            path: '/api/admin/financing/${widget.project.s('id')}/facilities',
            builder: (context, data, _) {
              final items = data.list('items');
              if (items.isEmpty) {
                return Text(
                  t(
                    'Нет действующих привязок без открытого запроса.',
                    'No active connections without an open request.',
                    'Ochiq so‘rovsiz faol bog‘lanish yo‘q.',
                  ),
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: _facility,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: t('Банк', 'Bank', 'Bank'),
                    ),
                    items: [
                      for (final item in items)
                        DropdownMenuItem(
                          value: item.s('id'),
                          child: Text(item.s('bank')),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _facility = value),
                  ),
                  TextField(
                    onChanged: (value) =>
                        setState(() => _reason = value.trim()),
                    maxLength: 1000,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: t(
                        'Причина запроса',
                        'Reason for the request',
                        'So‘rov sababi',
                      ),
                    ),
                  ),
                  Text(
                    t(
                      'Если банк подтвердит запрос, привязка закроется для новых траншей. История сохранится.',
                      'If the bank confirms, the connection closes for new tranches. Its history stays.',
                      'Bank tasdiqlasa, yangi transhlar uchun bog‘lanish yopiladi. Tarix saqlanadi.',
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: _busy || _facility == null || _reason.isEmpty
              ? null
              : _send,
          child: Text(
            t('Отправить в банк', 'Send to the bank', 'Bankka yuborish'),
          ),
        ),
      ],
    );
  }
}
