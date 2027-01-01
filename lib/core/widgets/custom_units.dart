import 'package:material_ui/material_ui.dart';
import 'package:sqflite/sqflite.dart';

import '../storage/app_database.dart';

class CustomUnitsRepository {
  CustomUnitsRepository({required this.database});
  final AppDatabase database;

  Future<List<Map<String, Object?>>> unitsForProduct(int productId) async =>
      (await database.database).rawQuery(
        '''
      SELECT cu.id,cu.name,pcu.base_quantity,COALESCE(pcu.is_favorite,0) AS is_favorite,
        CASE WHEN pcu.id IS NULL THEN 0 ELSE 1 END AS is_configured
      FROM custom_units cu LEFT JOIN product_custom_units pcu
        ON pcu.custom_unit_id=cu.id AND pcu.product_id=?
      ORDER BY COALESCE(pcu.is_favorite,0) DESC,cu.name COLLATE NOCASE
    ''',
        [productId],
      );

  Future<Map<String, Object?>?> favoriteForProduct(int productId) async {
    final rows = await (await database.database).rawQuery(
      '''
      SELECT cu.id,cu.name,pcu.base_quantity,pcu.is_favorite
      FROM product_custom_units pcu JOIN custom_units cu ON cu.id=pcu.custom_unit_id
      WHERE pcu.product_id=? AND pcu.is_favorite=1 ORDER BY pcu.updated_at DESC LIMIT 1
    ''',
      [productId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, Object?>?> unitById(int customUnitId) async {
    final rows = await (await database.database).query(
      'custom_units',
      columns: ['id', 'name'],
      where: 'id = ?',
      whereArgs: [customUnitId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, Object?>> saveForProduct({
    required int productId,
    required String name,
    required double baseQuantity,
  }) async {
    final normalized = name.trim();
    if (normalized.isEmpty)
      throw ArgumentError(
        '\u0423\u043a\u0430\u0436\u0438\u0442\u0435 \u043d\u0430\u0437\u0432\u0430\u043d\u0438\u0435 \u0435\u0434\u0438\u043d\u0438\u0446\u044b.',
      );
    if (!baseQuantity.isFinite || baseQuantity <= 0)
      throw ArgumentError(
        '\u041a\u043e\u044d\u0444\u0444\u0438\u0446\u0438\u0435\u043d\u0442 \u0434\u043e\u043b\u0436\u0435\u043d \u0431\u044b\u0442\u044c \u0431\u043e\u043b\u044c\u0448\u0435 \u043d\u0443\u043b\u044f.',
      );
    final db = await database.database;
    return database.runTransaction(db, (txn) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await txn.insert('custom_units', {
        'name': normalized,
        'created_at': now,
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      final rows = await txn.query(
        'custom_units',
        columns: ['id', 'name'],
        where: 'name=?',
        whereArgs: [normalized],
        limit: 1,
      );
      if (rows.isEmpty)
        throw StateError(
          '\u041d\u0435 \u0443\u0434\u0430\u043b\u043e\u0441\u044c \u0441\u043e\u0437\u0434\u0430\u0442\u044c \u0435\u0434\u0438\u043d\u0438\u0446\u0443.',
        );
      final unit = rows.first, unitId = unit['id'] as int;
      await txn.update(
        'product_custom_units',
        {'is_favorite': 0},
        where: 'product_id=?',
        whereArgs: [productId],
      );
      await txn.insert('product_custom_units', {
        'product_id': productId,
        'custom_unit_id': unitId,
        'base_quantity': baseQuantity,
        'is_favorite': 1,
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return {
        'id': unitId,
        'name': unit['name'],
        'base_quantity': baseQuantity,
        'is_favorite': 1,
        'is_configured': 1,
      };
    });
  }

  /// Links an existing global unit by its exact ID without replacing any
  /// previously configured product unit. The multiplier is per product.
  Future<void> linkExistingForProduct({
    required int productId,
    required int customUnitId,
    required double baseQuantity,
  }) async {
    _validateNewFactor(baseQuantity);
    final db = await database.database;
    await database.runTransaction(db, (txn) async {
      final rows = await txn.query(
        'custom_units',
        columns: ['id'],
        where: 'id=?',
        whereArgs: [customUnitId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Единица больше не существует.');
      final existing = await txn.query(
        'product_custom_units',
        columns: ['id'],
        where: 'product_id=? AND custom_unit_id=?',
        whereArgs: [productId, customUnitId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        throw StateError('Эта единица уже настроена для товара.');
      }
      await _insertNewProductUnit(txn, productId, customUnitId, baseQuantity);
    });
  }

  /// Explicit creation path: a duplicate name belongs in the selection list,
  /// not in another global dictionary entry (SQLite NOCASE is ASCII-only).
  Future<void> createUnitForProduct({
    required int productId,
    required String name,
    required double baseQuantity,
  }) async {
    final normalized = name.trim();
    if (normalized.isEmpty) throw ArgumentError('Укажите название единицы.');
    _validateNewFactor(baseQuantity);
    final db = await database.database;
    await database.runTransaction(db, (txn) async {
      final units = await txn.query('custom_units', columns: ['name']);
      if (units.any(
        (unit) =>
            (unit['name'] as String).trim().toLowerCase() ==
            normalized.toLowerCase(),
      )) {
        throw StateError('Единица уже существует. Выберите её из списка.');
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final unitId = await txn.insert('custom_units', {
        'name': normalized,
        'created_at': now,
        'updated_at': now,
      });
      await _insertNewProductUnit(txn, productId, unitId, baseQuantity);
    });
  }

  void _validateNewFactor(double value) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError('Коэффициент должен быть больше нуля.');
    }
  }

  Future<void> _insertNewProductUnit(
    Transaction txn,
    int productId,
    int customUnitId,
    double baseQuantity,
  ) async {
    await txn.update(
      'product_custom_units',
      {'is_favorite': 0},
      where: 'product_id=?',
      whereArgs: [productId],
    );
    await txn.insert('product_custom_units', {
      'product_id': productId,
      'custom_unit_id': customUnitId,
      'base_quantity': baseQuantity,
      'is_favorite': 1,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> updateFactor({
    required int productId,
    required int customUnitId,
    required double baseQuantity,
  }) async {
    if (!baseQuantity.isFinite || baseQuantity <= 0)
      throw ArgumentError(
        '\u041a\u043e\u044d\u0444\u0444\u0438\u0446\u0438\u0435\u043d\u0442 \u0434\u043e\u043b\u0436\u0435\u043d \u0431\u044b\u0442\u044c \u0431\u043e\u043b\u044c\u0448\u0435 \u043d\u0443\u043b\u044f.',
      );
    final n = await (await database.database).update(
      'product_custom_units',
      {
        'base_quantity': baseQuantity,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'product_id=? AND custom_unit_id=?',
      whereArgs: [productId, customUnitId],
    );
    if (n != 1)
      throw StateError(
        '\u0415\u0434\u0438\u043d\u0438\u0446\u0430 \u0442\u043e\u0432\u0430\u0440\u0430 \u043d\u0435 \u043d\u0430\u0439\u0434\u0435\u043d\u0430.',
      );
  }

  Future<void> setFavorite(int productId, int customUnitId) async {
    final db = await database.database;
    await database.runTransaction(db, (txn) async {
      await txn.update(
        'product_custom_units',
        {'is_favorite': 0},
        where: 'product_id=?',
        whereArgs: [productId],
      );
      await txn.update(
        'product_custom_units',
        {'is_favorite': 1, 'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'product_id=? AND custom_unit_id=?',
        whereArgs: [productId, customUnitId],
      );
    });
  }

  Future<void> removeFromProduct(int productId, int customUnitId) async =>
      (await database.database).delete(
        'product_custom_units',
        where: 'product_id=? AND custom_unit_id=?',
        whereArgs: [productId, customUnitId],
      );
}

class CustomUnitSelector extends StatefulWidget {
  const CustomUnitSelector({
    super.key,
    required this.repository,
    required this.productId,
    required this.baseUnit,
    required this.selectedUnit,
    required this.onChanged,
    this.buttonSpacing = 0,
  });
  final CustomUnitsRepository repository;
  final int productId;
  final String baseUnit;
  final Map<String, Object?>? selectedUnit;
  final ValueChanged<Map<String, Object?>?> onChanged;
  final double buttonSpacing;
  @override
  State<CustomUnitSelector> createState() => _CustomUnitSelectorState();
}

class _CustomUnitSelectorState extends State<CustomUnitSelector> {
  List<Map<String, Object?>> units = [];
  bool loading = false;
  @override
  void initState() {
    super.initState();
  }

  Future<void> load() async {
    final r = await widget.repository.unitsForProduct(widget.productId);
    if (mounted)
      setState(() {
        units = r;
        loading = false;
      });
  }

  Future<double?> askFactor({double? initial}) async {
    var factorInput = initial == null ? '' : fmt(initial);
    final result = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: const Text(
          '\u041a\u043e\u044d\u0444\u0444\u0438\u0446\u0438\u0435\u043d\u0442 \u043f\u0435\u0440\u0435\u0441\u0447\u0451\u0442\u0430',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '\u0421\u043a\u043e\u043b\u044c\u043a\u043e ${widget.baseUnit} \u0432 \u043e\u0434\u043d\u043e\u0439 \u0432\u044b\u0431\u0440\u0430\u043d\u043d\u043e\u0439 \u0435\u0434\u0438\u043d\u0438\u0446\u0435?',
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: factorInput,
              onChanged: (value) => factorInput = value,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText:
                    '\u041a\u043e\u043b\u0438\u0447\u0435\u0441\u0442\u0432\u043e ${widget.baseUnit}',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('\u041e\u0442\u043c\u0435\u043d\u0430'),
          ),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(
                factorInput.trim().replaceAll(',', '.'),
              );
              if (v != null && v.isFinite && v > 0) Navigator.pop(ctx, v);
            },
            child: const Text(
              '\u0421\u043e\u0445\u0440\u0430\u043d\u0438\u0442\u044c',
            ),
          ),
        ],
      ),
    );
    return result;
  }

  Future<Map<String, Object?>?> askNew() async {
    var nameInput = '', factorInput = '';
    final data = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: const Text(
          '\u041d\u043e\u0432\u0430\u044f \u0435\u0434\u0438\u043d\u0438\u0446\u0430 \u0438\u0437\u043c\u0435\u0440\u0435\u043d\u0438\u044f',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              onChanged: (value) => nameInput = value,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: '\u041d\u0430\u0437\u0432\u0430\u043d\u0438\u0435 (\u043d\u0430\u043f\u0440\u0438\u043c\u0435\u0440, \u043f\u0430\u043a)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              onChanged: (value) => factorInput = value,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText:
                    '\u0421\u043a\u043e\u043b\u044c\u043a\u043e ${widget.baseUnit} \u0432 \u043e\u0434\u043d\u043e\u0439 \u0435\u0434\u0438\u043d\u0438\u0446\u0435?',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('\u041e\u0442\u043c\u0435\u043d\u0430'),
          ),
          FilledButton(
            onPressed: () {
              final name = nameInput.trim(),
                  factor = double.tryParse(
                    factorInput.trim().replaceAll(',', '.'),
                  );
              if (name.isNotEmpty &&
                  factor != null &&
                  factor.isFinite &&
                  factor > 0)
                Navigator.pop(ctx, {'name': name, 'factor': factor});
            },
            child: const Text('\u0421\u043e\u0437\u0434\u0430\u0442\u044c'),
          ),
        ],
      ),
    );
    return data;
  }

  Future<void> create() async {
    final data = await askNew();
    if (data == null) return;
    try {
      final saved = await widget.repository.saveForProduct(
        productId: widget.productId,
        name: data['name'] as String,
        baseQuantity: data['factor'] as double,
      );
      await load();
      widget.onChanged(saved);
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '\u041d\u0435 \u0443\u0434\u0430\u043b\u043e\u0441\u044c \u0441\u043e\u0437\u0434\u0430\u0442\u044c \u0435\u0434\u0438\u043d\u0438\u0446\u0443: $e',
            ),
          ),
        );
    }
  }

  Future<void> choose() async {
    if (loading) return;
    await load();
    if (!mounted) return;
    final u = await showModalBottomSheet<Map<String, Object?>?>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.scale_outlined),
              title: Text(widget.baseUnit),
              subtitle: const Text(
                '\u041e\u0441\u043d\u043e\u0432\u043d\u0430\u044f \u0435\u0434\u0438\u043d\u0438\u0446\u0430 \u0442\u043e\u0432\u0430\u0440\u0430',
              ),
              onTap: () => Navigator.pop(ctx, {'id': null}),
            ),
            const Divider(height: 1),
            for (final x in units)
              ListTile(
                leading: Icon(
                  x['is_favorite'] == 1 ? Icons.star : Icons.straighten,
                ),
                title: Text(x['name'] as String),
                subtitle: Text(
                  x['is_configured'] == 1
                      ? '1 ${x['name']} = ${fmt((x['base_quantity'] as num).toDouble())} ${widget.baseUnit}'
                      : '\u0414\u043b\u044f \u0442\u043e\u0432\u0430\u0440\u0430 \u0435\u0449\u0451 \u043d\u0435 \u0437\u0430\u0434\u0430\u043d \u043f\u0435\u0440\u0435\u0441\u0447\u0451\u0442',
                ),
                onTap: () => Navigator.pop(ctx, x),
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: const Text(
                '\u0421\u043e\u0437\u0434\u0430\u0442\u044c \u043d\u043e\u0432\u0443\u044e \u0435\u0434\u0438\u043d\u0438\u0446\u0443',
              ),
              onTap: () => Navigator.pop(ctx, {'create': true}),
            ),
          ],
        ),
      ),
    );
    if (u == null) return;
    if (u['create'] == true) {
      await create();
      return;
    }
    if (u['id'] == null) {
      widget.onChanged(null);
      return;
    }
    var factor = (u['base_quantity'] as num?)?.toDouble();
    if (u['is_configured'] != 1 || factor == null) {
      factor = await askFactor();
      if (factor == null) return;
    }
    final saved = await widget.repository.saveForProduct(
      productId: widget.productId,
      name: u['name'] as String,
      baseQuantity: factor,
    );
    await load();
    widget.onChanged(saved);
  }

  Future<void> editSelected() async {
    final u = widget.selectedUnit;
    if (u == null) return;
    final f = await askFactor(initial: (u['base_quantity'] as num).toDouble());
    if (f == null) return;
    await widget.repository.updateFactor(
      productId: widget.productId,
      customUnitId: u['id'] as int,
      baseQuantity: f,
    );
    await widget.repository.setFavorite(widget.productId, u['id'] as int);
    await load();
    widget.onChanged({...u, 'base_quantity': f});
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.selectedUnit,
        label = u?['name'] as String? ?? widget.baseUnit;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: loading ? null : choose,
            icon: const Icon(Icons.straighten),
            label: Text(
              '\u0415\u0434\u0438\u043d\u0438\u0446\u0430: $label',
              softWrap: true,
            ),
          ),
        ),
        if (u != null) ...[
          SizedBox(width: widget.buttonSpacing),
          IconButton(
            tooltip: '\u0418\u0437\u043c\u0435\u043d\u0438\u0442\u044c \u043f\u0435\u0440\u0435\u0441\u0447\u0451\u0442 \u0434\u043b\u044f \u044d\u0442\u043e\u0433\u043e \u0442\u043e\u0432\u0430\u0440\u0430',
            onPressed: editSelected,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
        SizedBox(width: widget.buttonSpacing),
        IconButton(
          tooltip: '\u0421\u043e\u0437\u0434\u0430\u0442\u044c \u0435\u0434\u0438\u043d\u0438\u0446\u0443 \u0438\u0437\u043c\u0435\u0440\u0435\u043d\u0438\u044f',
          onPressed: create,
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }
}

class ProductCustomUnitsEditor extends StatefulWidget {
  const ProductCustomUnitsEditor({
    super.key,
    required this.repository,
    required this.productId,
    required this.baseUnit,
  });
  final CustomUnitsRepository repository;
  final int productId;
  final String baseUnit;
  @override
  State<ProductCustomUnitsEditor> createState() =>
      _ProductCustomUnitsEditorState();
}

class _ProductCustomUnitsEditorState extends State<ProductCustomUnitsEditor> {
  List<Map<String, Object?>> units = [];
  List<Map<String, Object?>> availableUnits = [];
  bool loading = true;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final rows = await widget.repository.unitsForProduct(widget.productId);
    if (mounted) {
      setState(() {
        units = rows.where((r) => r['is_configured'] == 1).toList();
        availableUnits = rows.where((r) => r['is_configured'] != 1).toList();
        loading = false;
      });
    }
  }

  void _showError(Object error) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить единицу: $error')),
      );
    }
  }

  Future<double?> _askFactor(Map<String, Object?> unit, {double? initial}) {
    // Let the route own the field's controller through its exit animation.
    // Disposing one immediately after showDialog resolves can leave TextField
    // using a disposed controller during Material's reverse transition.
    var value = initial == null ? '' : fmt(initial);
    return showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: Text('Единица «${unit['name']}»'),
        content: TextFormField(
          initialValue: value,
          onChanged: (text) => value = text,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Сколько ${widget.baseUnit} в одной ${unit['name']}?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final factor = double.tryParse(value.trim().replaceAll(',', '.'));
              if (factor != null && factor.isFinite && factor > 0) {
                Navigator.pop(ctx, factor);
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  Future<void> choose() async {
    if (busy || loading || availableUnits.isEmpty) return;
    setState(() => busy = true);
    try {
      final selected = await showModalBottomSheet<Map<String, Object?>>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Выберите дополнительную единицу'),
              ),
              for (final unit in availableUnits)
                ListTile(
                  leading: const Icon(Icons.straighten),
                  title: Text(unit['name'] as String),
                  onTap: () => Navigator.pop(ctx, unit),
                ),
            ],
          ),
        ),
      );
      if (!mounted || selected == null) return;
      final factor = await _askFactor(selected);
      if (!mounted || factor == null) return;
      await widget.repository.linkExistingForProduct(
        productId: widget.productId,
        customUnitId: selected['id'] as int,
        baseQuantity: factor,
      );
      await load();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> add() async {
    if (busy || loading) return;
    setState(() => busy = true);
    try {
      var nameInput = '', factorInput = '';
      final data = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 16,
          ),
          title: const Text('Новая единица измерения'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                onChanged: (value) => nameInput = value,
                decoration: const InputDecoration(
                  labelText: 'Название (например, пак)',
                ),
              ),
              TextField(
                onChanged: (value) => factorInput = value,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Количество ${widget.baseUnit} в одной единице',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameInput.trim();
                final factor = double.tryParse(
                  factorInput.trim().replaceAll(',', '.'),
                );
                if (name.isNotEmpty &&
                    factor != null &&
                    factor.isFinite &&
                    factor > 0) {
                  Navigator.pop(ctx, {'name': name, 'factor': factor});
                }
              },
              child: const Text('Добавить'),
            ),
          ],
        ),
      );
      if (data == null || !mounted) return;
      await widget.repository.createUnitForProduct(
        productId: widget.productId,
        name: data['name'] as String,
        baseQuantity: data['factor'] as double,
      );
      await load();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit(Map<String, Object?> u) async {
    if (busy || loading) return;
    setState(() => busy = true);
    try {
      final value = await _askFactor(
        u,
        initial: (u['base_quantity'] as num).toDouble(),
      );
      if (value == null || !mounted) return;
      await widget.repository.updateFactor(
        productId: widget.productId,
        customUnitId: u['id'] as int,
        baseQuantity: value,
      );
      await load();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '\u0414\u043e\u043f\u043e\u043b\u043d\u0438\u0442\u0435\u043b\u044c\u043d\u044b\u0435 \u0435\u0434\u0438\u043d\u0438\u0446\u044b',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                tooltip: 'Создать новую единицу',
                onPressed: loading || busy ? null : add,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          OutlinedButton.icon(
            onPressed: loading || busy || availableUnits.isEmpty
                ? null
                : choose,
            icon: const Icon(Icons.list_alt),
            label: const Text('Выбрать существующую', softWrap: true),
          ),
          if (loading) const LinearProgressIndicator(),
          if (!loading && units.isEmpty)
            const Text(
              '\u0414\u043e\u043f\u043e\u043b\u043d\u0438\u0442\u0435\u043b\u044c\u043d\u044b\u0435 \u0435\u0434\u0438\u043d\u0438\u0446\u044b \u043d\u0435 \u043d\u0430\u0441\u0442\u0440\u043e\u0435\u043d\u044b',
            ),
          for (final u in units)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                u['is_favorite'] == 1 ? Icons.star : Icons.straighten,
              ),
              title: Text(u['name'] as String),
              subtitle: Text(
                '1 ${u['name']} = ${fmt((u['base_quantity'] as num).toDouble())} ${widget.baseUnit}',
              ),
              trailing: Wrap(
                spacing: 0,
                children: [
                  IconButton(
                    tooltip: '\u0421\u0434\u0435\u043b\u0430\u0442\u044c \u0438\u0437\u0431\u0440\u0430\u043d\u043d\u043e\u0439',
                    onPressed: () async {
                      await widget.repository.setFavorite(
                        widget.productId,
                        u['id'] as int,
                      );
                      await load();
                    },
                    icon: const Icon(Icons.star_outline),
                  ),
                  IconButton(
                    tooltip: '\u0418\u0437\u043c\u0435\u043d\u0438\u0442\u044c \u043a\u043e\u043b\u0438\u0447\u0435\u0441\u0442\u0432\u043e',
                    onPressed: () => edit(u),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                  IconButton(
                    tooltip: '\u0423\u0431\u0440\u0430\u0442\u044c \u0443 \u044d\u0442\u043e\u0433\u043e \u0442\u043e\u0432\u0430\u0440\u0430',
                    onPressed: () async {
                      await widget.repository.removeFromProduct(
                        widget.productId,
                        u['id'] as int,
                      );
                      await load();
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

String fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();
