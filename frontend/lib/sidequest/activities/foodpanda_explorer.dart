import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/quest_destination.dart';

class FoodpandaExplorer extends StatefulWidget {
  final bool locked;
  final bool Function(QuestDestination destination) isNominated;
  final ValueChanged<QuestDestination> onNominate;

  const FoodpandaExplorer({
    super.key,
    required this.locked,
    required this.isNominated,
    required this.onNominate,
  });

  @override
  State<FoodpandaExplorer> createState() => _FoodpandaExplorerState();
}

class _FoodpandaExplorerState extends State<FoodpandaExplorer> {
  static final Uri _foodpandaDhaka =
      Uri.parse('https://www.foodpanda.com.bd/city/dhaka');

  final TextEditingController _restaurant = TextEditingController();
  final TextEditingController _budget = TextEditingController();

  @override
  void dispose() {
    _restaurant.dispose();
    _budget.dispose();
    super.dispose();
  }

  Future<void> _openFoodpanda() async {
    final opened = await launchUrl(
      _foodpandaDhaka,
      mode: LaunchMode.externalApplication,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Foodpanda.')),
      );
    }
  }

  QuestDestination? _buildDestination({bool showError = true}) {
    final restaurant = _restaurant.text.trim();
    final budget = int.tryParse(_budget.text.replaceAll(',', '').trim());

    if (restaurant.isEmpty || budget == null || budget <= 0) {
      if (showError) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enter the restaurant name and estimated budget.'),
          ),
        );
      }
      return null;
    }

    final key = 'foodpanda:${restaurant.toLowerCase()}:$budget';
    return QuestDestination(
      questDestinationId(key),
      restaurant,
      'Eating Out',
      'Dhaka',
      budget,
      'Estimated budget per person: ৳$budget',
      Icons.restaurant,
      sourceUrl: _foodpandaDhaka.toString(),
      sourceName: 'Foodpanda Bangladesh',
      sourceId: key,
      priceLabel: 'Estimated ৳$budget per person',
    );
  }

  void _nominate() {
    if (widget.locked) return;
    final destination = _buildDestination();
    if (destination == null) return;
    if (widget.isNominated(destination)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('This restaurant option is already nominated.'),
        ),
      );
      return;
    }
    widget.onNominate(destination);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final preview = _buildDestination(showError: false);
    final nominated = preview != null && widget.isNominated(preview);

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Row(
          children: [
            Icon(Icons.restaurant, color: Color(0xFFE21B70)),
            SizedBox(width: 9),
            Text(
              'Foodpanda • Dhaka',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Browse restaurants on Foodpanda. Return to SideQuest and enter '
          'only the restaurant name and your estimated budget per person.',
          style: TextStyle(color: Colors.white70, height: 1.45),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: widget.locked ? null : _openFoodpanda,
            icon: const Icon(Icons.open_in_new),
            label: const Text('Browse Foodpanda — Dhaka'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE21B70),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ),
        const Divider(height: 30),
        const Text(
          'Add restaurant to SideQuest',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _restaurant,
          enabled: !widget.locked,
          textCapitalization: TextCapitalization.words,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Restaurant name',
            hintText: 'Enter the restaurant you found on Foodpanda',
          ),
        ),
        TextField(
          controller: _budget,
          enabled: !widget.locked,
          keyboardType: TextInputType.number,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Estimated budget per person',
            prefixText: '৳ ',
            hintText: 'e.g. 800',
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: widget.locked || nominated ? null : _nominate,
          icon: Icon(nominated ? Icons.check : Icons.how_to_vote),
          label: Text(
            nominated ? 'Already nominated' : 'Add restaurant to group voting',
          ),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFE21B70),
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'Foodpanda catalogue and menu data are not automatically imported. '
          'The restaurant name and estimated budget are entered by the user.',
          style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.4),
        ),
      ],
    );
  }
}
