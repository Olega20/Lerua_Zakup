import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../domain/api_connection_state.dart';

class ConnectivityIndicator extends StatefulWidget {
  const ConnectivityIndicator({
    super.key,
    required this.statuses,
    this.showLabel = false,
  });

  final Stream<ApiConnectionState> statuses;
  final bool showLabel;

  @override
  State<ConnectivityIndicator> createState() => _ConnectivityIndicatorState();
}

class _ConnectivityIndicatorState extends State<ConnectivityIndicator> {
  StreamSubscription<ApiConnectionState>? _subscription;
  ApiConnectionState _status = ApiConnectionState.offline;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(covariant ConnectivityIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.statuses != widget.statuses) _listen();
  }

  void _listen() {
    _subscription?.cancel();
    _subscription = widget.statuses.listen((status) {
      if (mounted && status != _status) setState(() => _status = status);
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = switch (_status) {
      ApiConnectionState.offline => 'МойСклад: нет соединения',
      ApiConnectionState.checking => 'МойСклад: проверка соединения',
      ApiConnectionState.connected => 'МойСклад: соединение установлено',
      ApiConnectionState.unavailable => 'МойСклад: сервис недоступен',
    };
    final bar = Semantics(
      key: const ValueKey('connectivity-indicator-slot'),
      container: true,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Container(
          key: const ValueKey('connectivity-indicator'),
          height: 4,
          width: double.infinity,
          color: switch (_status) {
            ApiConnectionState.offline => Colors.red,
            ApiConnectionState.connected => Colors.green,
            ApiConnectionState.checking ||
            ApiConnectionState.unavailable => Colors.amber,
          },
        ),
      ),
    );
    if (!widget.showLabel) return bar;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        bar,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(label, style: Theme.of(context).textTheme.labelSmall),
        ),
      ],
    );
  }
}
