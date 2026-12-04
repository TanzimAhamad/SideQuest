import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/toggi_service.dart';
import '../models/quest_destination.dart';

class ToggiExplorer extends StatefulWidget {
  final bool locked;
  final bool Function(QuestDestination destination) isNominated;
  final ValueChanged<QuestDestination> onNominate;

  const ToggiExplorer({
    super.key,
    required this.locked,
    required this.isNominated,
    required this.onNominate,
  });

  @override
  State<ToggiExplorer> createState() => _ToggiExplorerState();
}

class _ToggiExplorerState extends State<ToggiExplorer> {
  static final Uri _shop = Uri.parse('https://www.toggifunworld.com/shop/');
  static final Uri _packagesPage =
      Uri.parse('https://www.toggifunworld.com/toggi-packages/');

  List<ToggiProduct> _activities = [];
  List<ToggiProduct> _packages = [];
  ToggiProduct? _selected;
  int? _entryFee;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        ToggiService.getActivities(refresh: refresh),
        ToggiService.getPackages(refresh: refresh),
      ]);
      if (!mounted) return;
      final activities = results[0];
      final entryTickets = activities.where((item) =>
          item.name.trim().toLowerCase().contains('entry ticket') &&
          item.estimatedPrice > 0).toList();
      final entry = entryTickets.isEmpty ? null : entryTickets.first;
      setState(() {
        _activities = activities;
        _packages = results[1];
        _entryFee = entry?.estimatedPrice;
        if (_selected != null) {
          final source = _selected!.type == 'package' ? _packages : _activities;
          final matching = source.where((item) => item.id == _selected!.id).toList();
          _selected = matching.isEmpty ? null : matching.first;
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(String value) async {
    final uri = Uri.tryParse(value);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the Toggi website.')),
        );
      }
    }
  }

  bool _isEntryTicket(ToggiProduct item) =>
      item.name.trim().toLowerCase().contains('entry ticket');

  int _estimatedTotal(ToggiProduct item) {
    final listed = item.estimatedPrice;
    if (listed <= 0) return 0;
    // Toggi package listings describe entry as included; do not add the entry
    // ticket again. For individual rides, add the separately scraped entry fee
    // when Toggi publishes it in its shop catalogue.
    if (item.type == 'package') return listed;
    return listed + (_entryFee ?? 0);
  }

  String _priceLabel(ToggiProduct item) {
    final listed = item.estimatedPrice;
    if (listed <= 0) return 'No price returned by Toggi';
    if (item.type == 'package') {
      return '৳$listed per person (package price scraped from Toggi)';
    }
    if (_entryFee != null) {
      return '৳$listed activity + ৳$_entryFee entry = ৳${_estimatedTotal(item)} per person';
    }
    return '৳$listed listed activity price per person; separate entry fee not found in catalogue';
  }

  QuestDestination _destination(ToggiProduct item) {
    final total = _estimatedTotal(item);
    final key = 'toggi:${item.type}:${item.id}:$total';
    final description = <String>[
      if (item.category.isNotEmpty) item.category,
      if ((item.description ?? '').isNotEmpty) item.description!,
      _priceLabel(item),
    ].join(' • ');
    return QuestDestination(
      questDestinationId(key),
      item.name,
      'Indoor Activities',
      'Bashundhara City, Panthapath, Dhaka',
      total,
      description,
      Icons.sports_esports,
      imageUrl: item.imageUrl,
      sourceUrl: item.url,
      sourceName: 'Toggi Fun World',
      sourceId: key,
      priceLabel: total > 0 ? 'Estimated ৳$total per person' : 'Price unavailable from Toggi catalogue',
    );
  }

  void _nominate(ToggiProduct item) {
    if (widget.locked) return;
    if (item.estimatedPrice <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Toggi did not publish a price for this item. It cannot receive an automatic budget estimate yet.')),
      );
      return;
    }
    final destination = _destination(item);
    if (widget.isNominated(destination)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This Toggi option is already nominated.')),
      );
      return;
    }
    widget.onNominate(destination);
    setState(() => _selected = item);
  }

  Widget _productCard(ToggiProduct item) {
    final selected = _selected?.id == item.id && _selected?.type == item.type;
    final already = widget.isNominated(_destination(item));
    final estimate = _estimatedTotal(item);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.all(10),
        isThreeLine: true,
        leading: SizedBox(
          width: 62,
          height: 72,
          child: item.imageUrl == null
              ? Icon(item.type == 'package' ? Icons.card_giftcard : Icons.sports_esports, size: 34)
              : Image.network(
                  item.imageUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Icon(Icons.sports_esports, size: 34),
                ),
        ),
        title: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          '${item.category}\n${estimate > 0 ? _priceLabel(item) : 'Price unavailable'}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Icon(
          already || selected ? Icons.check_circle : Icons.add_circle_outline,
          color: already || selected ? Colors.green : null,
        ),
        onTap: widget.locked || _isEntryTicket(item)
            ? null
            : () => setState(() => _selected = item),
        onLongPress: widget.locked ? null : () => _open(item.url),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final nominated = selected != null && widget.isNominated(_destination(selected));
    final selectableActivities = _activities.where((item) => !_isEntryTicket(item)).toList();

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Toggi Fun World',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            ),
            IconButton(
              onPressed: _loading ? null : () => _load(refresh: true),
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh scraped Toggi catalogue and prices',
            ),
          ],
        ),
        const Text(
          'Activities, packages, images and listed prices are retrieved automatically from Toggi. '
          'Individual activity estimates include the separately listed entry fee when available; '
          'package prices are treated as per-person totals.',
          style: TextStyle(color: Colors.white70, height: 1.4),
        ),
        if (_entryFee != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Scraped entry ticket: ৳$_entryFee per person',
                style: const TextStyle(color: Colors.lightGreenAccent)),
          ),
        if (_loading) const Padding(
          padding: EdgeInsets.all(14),
          child: Center(child: CircularProgressIndicator()),
        ),
        if (_error != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_error!, style: const TextStyle(color: Colors.orangeAccent)),
                  TextButton.icon(
                    onPressed: () => _load(refresh: true),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Try again'),
                  ),
                ],
              ),
            ),
          ),
        if (!_loading && selectableActivities.isEmpty && _packages.isEmpty && _error == null)
          const Text('Toggi returned no activity or package listings.'),
        if (selectableActivities.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('Games & Rides', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ...selectableActivities.map(_productCard),
        ],
        if (_packages.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('Packages', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ..._packages.map(_productCard),
        ],
        if (selected != null) ...[
          const Divider(height: 28),
          const Text('Selected option', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          Text(selected.name),
          const SizedBox(height: 5),
          Text(
            _priceLabel(selected),
            style: const TextStyle(color: Colors.lightGreenAccent),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: widget.locked || nominated || selected.estimatedPrice <= 0
                ? null
                : () => _nominate(selected),
            icon: Icon(nominated ? Icons.check : Icons.how_to_vote),
            label: Text(nominated ? 'Already nominated' : 'Add automatically priced option to voting'),
          ),
        ],
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () => _open(_shop.toString()),
          icon: const Icon(Icons.open_in_new),
          label: const Text('Verify official Toggi activity prices'),
        ),
        OutlinedButton.icon(
          onPressed: () => _open(_packagesPage.toString()),
          icon: const Icon(Icons.card_giftcard),
          label: const Text('Verify official Toggi packages'),
        ),
        const Text(
          'Prices are scraped from Toggi public product pages and may change. Package totals are not combined with the entry ticket again. SideQuest does not purchase tickets.',
          style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.4),
        ),
      ],
    );
  }
}
