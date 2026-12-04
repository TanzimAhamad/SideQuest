import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/movie_service.dart';
import '../models/quest_destination.dart';

class MovieExplorer extends StatefulWidget {
  final bool locked;
  final bool Function(QuestDestination destination) isNominated;
  final ValueChanged<QuestDestination> onNominate;

  const MovieExplorer({
    super.key,
    required this.locked,
    required this.isNominated,
    required this.onNominate,
  });

  @override
  State<MovieExplorer> createState() => _MovieExplorerState();
}

class _ScreeningChoice {
  final String hall;
  final String time;
  final String bookingUrl;

  const _ScreeningChoice({
    required this.hall,
    required this.time,
    required this.bookingUrl,
  });

  String get label => '$hall • $time';

  @override
  bool operator ==(Object other) =>
      other is _ScreeningChoice &&
      other.hall == hall && other.time == time && other.bookingUrl == bookingUrl;

  @override
  int get hashCode => Object.hash(hall, time, bookingUrl);
}

class _MovieExplorerState extends State<MovieExplorer> {
  static final Uri _nowShowing = Uri.parse('https://www.blockbusterbd.com/');
  static final Uri _schedulePage =
      Uri.parse('https://www.blockbusterbd.com/Schedule');

  List<BlockbusterMovie> _movies = [];
  List<BlockbusterSchedule> _schedule = [];
  BlockbusterMovie? _selectedMovie;
  _ScreeningChoice? _selectedScreening;
  DateTime _date = DateTime.now();
  bool _loadingMovies = false;
  bool _loadingSchedule = false;
  String? _movieError;
  String? _scheduleError;

  @override
  void initState() {
    super.initState();
    _loadMovies();
    _loadSchedule(_date);
  }

  Future<void> _loadMovies() async {
    setState(() {
      _loadingMovies = true;
      _movieError = null;
    });
    try {
      final movies = await MovieService.getNowShowing();
      if (!mounted) return;
      setState(() {
        _movies = movies;
        if (_selectedMovie != null) {
          final matching = movies.where((m) => m.id == _selectedMovie!.id).toList();
          _selectedMovie = matching.isEmpty ? null : matching.first;
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _movieError = error.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loadingMovies = false);
    }
  }

  Future<void> _loadSchedule(DateTime date) async {
    setState(() {
      _loadingSchedule = true;
      _scheduleError = null;
      _schedule = [];
      _selectedScreening = null;
    });
    try {
      final result = await MovieService.getSchedule(date);
      if (mounted) setState(() => _schedule = result);
    } catch (error) {
      if (mounted) {
        setState(() => _scheduleError = error.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loadingSchedule = false);
    }
  }

  List<_ScreeningChoice> _screeningsFor(BlockbusterMovie movie) {
    final matches = _schedule.where((item) =>
        item.movieId == movie.id ||
        item.title.trim().toLowerCase() == movie.title.trim().toLowerCase());
    final choices = <_ScreeningChoice>[];
    for (final item in matches) {
      for (final hall in item.halls) {
        for (final showtime in hall.showtimes) {
          choices.add(_ScreeningChoice(
            hall: hall.name,
            time: showtime.time,
            bookingUrl: showtime.bookingUrl,
          ));
        }
      }
    }
    return choices;
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(DateTime(today.year, today.month, today.day))
          ? today
          : _date,
      firstDate: DateTime(today.year, today.month, today.day),
      lastDate: DateTime(today.year, today.month, today.day + 14),
    );
    if (picked != null) {
      setState(() => _date = picked);
      await _loadSchedule(picked);
    }
  }

  String _dateLabel(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

  Future<void> _open(String value) async {
    final uri = Uri.tryParse(value);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the Blockbuster page.')),
        );
      }
    }
  }

  QuestDestination _destination(BlockbusterMovie movie) {
    final price = movie.estimatedPrice;
    final screening = _selectedScreening;
    final dateText = _dateLabel(_date);
    final screeningText = screening == null
        ? 'Showtime to be confirmed'
        : '${screening.hall} • ${screening.time}';
    final key = 'blockbuster:${movie.id}:${dateText}:${screening?.label ?? 'tbd'}';
    return QuestDestination(
      questDestinationId(key),
      movie.title,
      'Movies',
      'Jamuna Future Park, Dhaka',
      price,
      '${movie.format} • $screeningText • Date: $dateText',
      Icons.movie,
      imageUrl: movie.posterUrl,
      sourceUrl: screening?.bookingUrl ?? movie.detailsUrl,
      sourceName: 'Blockbuster Cinemas',
      sourceId: key,
      scheduledAt: DateTime(_date.year, _date.month, _date.day),
      priceLabel: price > 0
          ? 'Estimated from ৳$price per person (Blockbuster listing)'
          : 'Ticket price not published in the retrieved listing',
    );
  }

  void _nominate(BlockbusterMovie movie) {
    if (widget.locked) return;
    final destination = _destination(movie);
    if (widget.isNominated(destination)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This movie option is already nominated.')),
      );
      return;
    }
    widget.onNominate(destination);
    setState(() {});
  }

  Widget _movieCard(BlockbusterMovie movie) {
    final selected = _selectedMovie?.id == movie.id;
    final price = movie.estimatedPrice;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.all(10),
        isThreeLine: true,
        leading: SizedBox(
          width: 76,
          height: 108,
          child: movie.posterUrl == null || movie.posterUrl!.trim().isEmpty
              ? const DecoratedBox(
                  decoration: BoxDecoration(color: Color(0x33222222)),
                  child: Icon(Icons.movie, size: 38),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    movie.posterUrl!,
                    fit: BoxFit.cover,
                    // Use the browser's native <img> element on Flutter Web.
                    // This allows public cross-origin poster images to render
                    // even when the image host does not provide fetch CORS headers.
                    webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
                    loadingBuilder: (context, child, progress) {
                      if (progress == null) return child;
                      return const DecoratedBox(
                        decoration: BoxDecoration(color: Color(0x33222222)),
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      );
                    },
                    errorBuilder: (_, __, ___) => const DecoratedBox(
                      decoration: BoxDecoration(color: Color(0x33222222)),
                      child: Icon(Icons.broken_image_outlined, size: 34),
                    ),
                  ),
                ),
        ),
        title: Text(movie.title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          '${movie.format} • ${movie.genre ?? 'Genre not listed'}\n'
          '${movie.rating ?? 'Rating not listed'} • '
          '${price > 0 ? 'Estimated from ৳$price/person' : 'Ticket price unavailable'}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Icon(
          selected ? Icons.check_circle : Icons.add_circle_outline,
          color: selected ? Colors.green : null,
        ),
        onTap: widget.locked
            ? null
            : () => setState(() {
                  _selectedMovie = movie;
                  _selectedScreening = null;
                }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final movie = _selectedMovie;
    final screenings = movie == null ? <_ScreeningChoice>[] : _screeningsFor(movie);
    final destination = movie == null ? null : _destination(movie);
    final nominated = destination != null && widget.isNominated(destination);

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Blockbuster Cinemas',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            ),
            IconButton(
              onPressed: _loadingMovies ? null : _loadMovies,
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh scraped movies and prices',
            ),
          ],
        ),
        const Text(
          'Movies, posters and published starting ticket prices are retrieved from Blockbuster. '
          'The displayed amount is an estimate; final seat prices may vary.',
          style: TextStyle(color: Colors.white70, height: 1.4),
        ),
        if (_loadingMovies) const LinearProgressIndicator(),
        if (_movieError != null)
          _errorCard(_movieError!, _loadMovies),
        if (!_loadingMovies && _movies.isEmpty && _movieError == null)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('Blockbuster did not return any current movie listings.'),
          ),
        ..._movies.map(_movieCard),
        if (movie != null) ...[
          const Divider(height: 28),
          const Text('Choose a screening',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          OutlinedButton.icon(
            onPressed: widget.locked ? null : _pickDate,
            icon: const Icon(Icons.calendar_today),
            label: Text('Show date: ${_dateLabel(_date)}'),
          ),
          if (_loadingSchedule) const LinearProgressIndicator(),
          if (_scheduleError != null) _errorCard(_scheduleError!, () => _loadSchedule(_date)),
          if (!_loadingSchedule && screenings.isEmpty && _scheduleError == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No showtimes for this movie were returned for the selected date. '
                'You can still nominate the movie; confirm its screening on Blockbuster.',
                style: TextStyle(color: Colors.white70),
              ),
            ),
          if (screenings.isNotEmpty)
            DropdownButtonFormField<_ScreeningChoice>(
              value: _selectedScreening,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Available hall and showtime'),
              items: screenings
                  .map((choice) => DropdownMenuItem(
                        value: choice,
                        child: Text(choice.label, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: widget.locked
                  ? null
                  : (choice) => setState(() => _selectedScreening = choice),
            ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(movie.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 5),
                  Text(priceLabel(movie)),
                  if (movie.estimatedPrice > 0)
                    const Text('This is the automatically retrieved starting price, not a guaranteed seat price.',
                        style: TextStyle(fontSize: 11, color: Colors.white60)),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: widget.locked || nominated ? null : () => _nominate(movie),
                    icon: Icon(nominated ? Icons.check : Icons.how_to_vote),
                    label: Text(nominated ? 'Already nominated' : 'Add movie to group voting'),
                  ),
                ],
              ),
            ),
          ),
        ],
        OutlinedButton.icon(
          onPressed: () => _open(_nowShowing.toString()),
          icon: const Icon(Icons.open_in_new),
          label: const Text('Open official Blockbuster listings'),
        ),
        OutlinedButton.icon(
          onPressed: () => _open(_schedulePage.toString()),
          icon: const Icon(Icons.calendar_month),
          label: const Text('Verify official showtimes and seat prices'),
        ),
      ],
    );
  }

  String priceLabel(BlockbusterMovie movie) => movie.estimatedPrice > 0
      ? 'Automatic budget estimate: from ৳${movie.estimatedPrice} per person'
      : 'Automatic budget estimate unavailable: no ticket price was returned by Blockbuster.';

  Widget _errorCard(String message, VoidCallback retry) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message, style: const TextStyle(color: Colors.orangeAccent)),
              TextButton.icon(
                onPressed: retry,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
}
