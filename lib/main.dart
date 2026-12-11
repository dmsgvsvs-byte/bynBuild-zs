import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// ───────────── البيانات: TheSportsDB (مفتاح تجريبي عام مجاني "3") ─────────────
const _base = 'https://www.thesportsdb.com/api/v1/json/3';

const leagues = <String, String>{
  'الدوري الإنجليزي': '4328',
  'الدوري الإسباني': '4335',
  'الدوري الإيطالي': '4332',
  'الدوري الألماني': '4331',
  'الدوري الفرنسي': '4334',
  'دوري الأبطال': '4480',
};

String _s(Object? v) {
  final t = v?.toString() ?? '';
  return t == 'null' ? '' : t;
}

int? _i(Object? v) => int.tryParse(_s(v));
String _two(int n) => n.toString().padLeft(2, '0');

class ApiError implements Exception {
  ApiError(this.msg);
  final String msg;
}

class Team {
  Team({
    required this.id,
    required this.name,
    this.badge = '',
    this.league = '',
    this.stadium = '',
    this.country = '',
  });

  final String id, name, badge, league, stadium, country;

  factory Team.fromApi(Map m) => Team(
        id: _s(m['idTeam']),
        name: _s(m['strTeam']),
        badge: _s(m['strBadge'] ?? m['strTeamBadge']),
        league: _s(m['strLeague']),
        stadium: _s(m['strStadium']),
        country: _s(m['strCountry']),
      );

  factory Team.fromJson(Map m) => Team(
        id: _s(m['id']),
        name: _s(m['name']),
        badge: _s(m['badge']),
        league: _s(m['league']),
        stadium: _s(m['stadium']),
        country: _s(m['country']),
      );

  Map<String, String> toJson() => {
        'id': id,
        'name': name,
        'badge': badge,
        'league': league,
        'stadium': stadium,
        'country': country,
      };
}

class Match {
  Match({
    required this.home,
    required this.away,
    required this.league,
    required this.status,
    this.hg,
    this.ag,
    this.when,
    this.hasTime = false,
  });

  final String home, away, league, status;
  final int? hg, ag;
  final DateTime? when;
  final bool hasTime;

  bool get played => hg != null && ag != null;

  factory Match.fromApi(Map m) {
    final date = _s(m['dateEvent']);
    final time = _s(m['strTime']);
    DateTime? when;
    var ht = false;
    if (date.isNotEmpty) {
      if (time.isNotEmpty) {
        when = DateTime.tryParse('${date}T${time}Z')?.toLocal();
        ht = when != null;
      }
      when ??= DateTime.tryParse(date);
    }
    return Match(
      home: _s(m['strHomeTeam']),
      away: _s(m['strAwayTeam']),
      league: _s(m['strLeague']),
      status: _s(m['strStatus']),
      hg: _i(m['intHomeScore']),
      ag: _i(m['intAwayScore']),
      when: when,
      hasTime: ht,
    );
  }

  String get dateText {
    final d = when;
    if (d == null) return '';
    final t = hasTime ? '  ${_two(d.hour)}:${_two(d.minute)}' : '';
    return '${d.day}/${d.month}/${d.year}$t';
  }

  String get statusText {
    switch (status.toUpperCase()) {
      case 'FT':
      case 'AET':
      case 'PEN':
      case 'MATCH FINISHED':
        return 'انتهت';
      case '1H':
      case '2H':
      case 'HT':
      case 'ET':
        return 'جارية';
      case 'PST':
      case 'POSTPONED':
        return 'مؤجلة';
      case 'CANC':
        return 'ملغاة';
      default:
        return '';
    }
  }
}

class Api {
  static Future<List<dynamic>> _get(
      String path, String key, [Map<String, String>? params]) async {
    try {
      final uri = Uri.parse('$_base/$path').replace(queryParameters: params);
      final r = await http.get(uri).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) {
        throw ApiError('تعذر جلب البيانات (${r.statusCode})');
      }
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      final v = j is Map ? j[key] : null;
      return v is List ? v : <dynamic>[];
    } on SocketException {
      throw ApiError('لا يوجد اتصال بالإنترنت');
    } on http.ClientException {
      throw ApiError('لا يوجد اتصال بالإنترنت');
    } on TimeoutException {
      throw ApiError('انتهت مهلة الاتصال، حاول مجدداً');
    } on FormatException {
      throw ApiError('استجابة غير صالحة من الخادم');
    }
  }

  static List<Match> _matches(List<dynamic> l, {required bool asc}) {
    final out = l.whereType<Map>().map(Match.fromApi).toList();
    out.sort((a, b) {
      final x = a.when, y = b.when;
      if (x == null || y == null) return 0;
      return asc ? x.compareTo(y) : y.compareTo(x);
    });
    return out;
  }

  static Future<List<Match>> leagueMatches(String id, bool next) async {
    final r = await _get(
        next ? 'eventsnextleague.php' : 'eventspastleague.php', 'events', {'id': id});
    return _matches(r, asc: next);
  }

  static Future<List<Map>> table(String id) async {
    final now = DateTime.now();
    final y = now.month >= 7 ? now.year : now.year - 1;
    for (final s in ['$y-${y + 1}', '${y - 1}-$y']) {
      final r = await _get('lookuptable.php', 'table', {'l': id, 's': s});
      if (r.isNotEmpty) {
        final rows = r.whereType<Map>().toList();
        rows.sort((a, b) =>
            (_i(a['intRank']) ?? 999).compareTo(_i(b['intRank']) ?? 999));
        return rows;
      }
    }
    return [];
  }

  static Future<List<Team>> searchTeams(String q) async {
    final r = await _get('searchteams.php', 'teams', {'t': q});
    return r.whereType<Map>().map(Team.fromApi).toList();
  }

  static Future<List<Match>> teamNext(String id) async =>
      _matches(await _get('eventsnext.php', 'events', {'id': id}), asc: true);

  static Future<List<Match>> teamLast(String id) async =>
      _matches(await _get('eventslast.php', 'results', {'id': id}), asc: false);
}

// ───────────── المفضلة ─────────────
class Favs extends ChangeNotifier {
  Favs._();
  static final i = Favs._();
  final List<Team> teams = [];

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    for (final s in p.getStringList('favs') ?? <String>[]) {
      try {
        teams.add(Team.fromJson(jsonDecode(s) as Map));
      } catch (_) {}
    }
  }

  bool has(String id) => teams.any((t) => t.id == id);

  Future<void> toggle(Team t) async {
    if (has(t.id)) {
      teams.removeWhere((x) => x.id == t.id);
    } else {
      teams.add(t);
    }
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setStringList(
        'favs', teams.map((e) => jsonEncode(e.toJson())).toList());
  }
}

// ───────────── التطبيق ─────────────
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Favs.i.load();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  ThemeData _theme(Brightness b) => ThemeData(
        useMaterial3: true,
        colorScheme:
            ColorScheme.fromSeed(seedColor: const Color(0xFF0B8A4A), brightness: b),
      );

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'كرة القدم',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  String league = leagues.values.first;
  static const titles = ['المباريات', 'الترتيب', 'الفرق', 'المفضلة'];

  @override
  Widget build(BuildContext context) {
    final Widget body;
    switch (tab) {
      case 0:
        body = MatchesTab(league: league);
        break;
      case 1:
        body = StandingsTab(league: league);
        break;
      case 2:
        body = const TeamsTab();
        break;
      default:
        body = const FavsTab();
    }
    return Scaffold(
      appBar: AppBar(title: Text(titles[tab])),
      body: Column(children: [
        if (tab < 2)
          SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                for (final e in leagues.entries)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      label: Text(e.key),
                      selected: league == e.value,
                      onSelected: (_) => setState(() => league = e.value),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(child: body),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (v) => setState(() => tab = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.sports_soccer), label: 'المباريات'),
          NavigationDestination(icon: Icon(Icons.leaderboard), label: 'الترتيب'),
          NavigationDestination(icon: Icon(Icons.search), label: 'الفرق'),
          NavigationDestination(icon: Icon(Icons.star), label: 'المفضلة'),
        ],
      ),
    );
  }
}

// ───────────── عنصر عام: تحميل / خطأ / إعادة المحاولة ─────────────
class AsyncView<T> extends StatefulWidget {
  const AsyncView({super.key, required this.load, required this.builder});
  final Future<T> Function() load;
  final Widget Function(T data) builder;
  @override
  State<AsyncView<T>> createState() => _AsyncViewState<T>();
}

class _AsyncViewState<T> extends State<AsyncView<T>> {
  late Future<T> f = widget.load();

  void retry() => setState(() => f = widget.load());

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: f,
        builder: (c, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (s.hasError) {
            final e = s.error;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.wifi_off, size: 48),
                  const SizedBox(height: 12),
                  Text(e is ApiError ? e.msg : 'حدث خطأ غير متوقع',
                      textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: retry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('إعادة المحاولة'),
                  ),
                ]),
              ),
            );
          }
          return widget.builder(s.data as T);
        },
      );
}

Widget emptyMsg(String t) => Center(
      child: Padding(padding: const EdgeInsets.all(24), child: Text(t, textAlign: TextAlign.center)),
    );

class TeamBadge extends StatelessWidget {
  const TeamBadge(this.url, {super.key, this.size = 32});
  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(Icons.shield_outlined, size: size);
    if (url.isEmpty) return SizedBox(width: size, height: size, child: fallback);
    return Image.network(
      url,
      width: size,
      height: size,
      cacheWidth: (size * 3).round(),
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

// ───────────── المباريات ─────────────
class MatchesTab extends StatefulWidget {
  const MatchesTab({super.key, required this.league});
  final String league;
  @override
  State<MatchesTab> createState() => _MatchesTabState();
}

class _MatchesTabState extends State<MatchesTab> {
  bool next = true;

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('القادمة')),
              ButtonSegment(value: false, label: Text('النتائج')),
            ],
            selected: {next},
            onSelectionChanged: (s) => setState(() => next = s.first),
          ),
        ),
        Expanded(
          child: AsyncView<List<Match>>(
            key: ValueKey('${widget.league}$next'),
            load: () => Api.leagueMatches(widget.league, next),
            builder: (l) => l.isEmpty
                ? emptyMsg('لا توجد مباريات متاحة حالياً (قد يكون الدوري في فترة توقف)')
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    itemCount: l.length,
                    itemBuilder: (_, i) => MatchTile(l[i]),
                  ),
          ),
        ),
      ]);
}

class MatchTile extends StatelessWidget {
  const MatchTile(this.m, {super.key});
  final Match m;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final score = m.played ? '${m.hg} - ${m.ag}' : 'VS';
    final st = m.statusText;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          if (m.league.isNotEmpty)
            Text(m.league, style: TextStyle(fontSize: 12, color: cs.primary)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: Text(m.home,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w600))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                  color: cs.primaryContainer, borderRadius: BorderRadius.circular(10)),
              child: Text(score,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            Expanded(
                child: Text(m.away,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 8),
          Text([m.dateText, st].where((e) => e.isNotEmpty).join('  •  '),
              textDirection: TextDirection.ltr,
              style: TextStyle(fontSize: 12, color: cs.outline)),
        ]),
      ),
    );
  }
}

// ───────────── الترتيب ─────────────
class StandingsTab extends StatelessWidget {
  const StandingsTab({super.key, required this.league});
  final String league;

  Widget _cell(String t, double w, {bool bold = false}) => SizedBox(
        width: w,
        child: Text(t,
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: bold ? FontWeight.bold : null)),
      );

  @override
  Widget build(BuildContext context) => AsyncView<List<Map>>(
        key: ValueKey(league),
        load: () => Api.table(league),
        builder: (rows) {
          if (rows.isEmpty) return emptyMsg('جدول الترتيب غير متاح لهذه البطولة حالياً');
          return ListView(padding: const EdgeInsets.all(12), children: [
            Row(children: [
              _cell('#', 28, bold: true),
              const Expanded(child: Text('الفريق', style: TextStyle(fontWeight: FontWeight.bold))),
              _cell('لعب', 34, bold: true),
              _cell('+/-', 38, bold: true),
              _cell('نقاط', 40, bold: true),
            ]),
            const Divider(),
            for (final r in rows)
              InkWell(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TeamPage(Team(
                      id: _s(r['idTeam']),
                      name: _s(r['strTeam']),
                      badge: _s(r['strBadge'] ?? r['strTeamBadge']),
                    )),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    _cell(_s(r['intRank']), 28),
                    TeamBadge(_s(r['strBadge'] ?? r['strTeamBadge']), size: 24),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_s(r['strTeam']), overflow: TextOverflow.ellipsis)),
                    _cell(_s(r['intPlayed']), 34),
                    _cell(_s(r['intGoalDifference']), 38),
                    _cell(_s(r['intPoints']), 40, bold: true),
                  ]),
                ),
              ),
          ]);
        },
      );
}

// ───────────── الفرق ─────────────
class TeamsTab extends StatefulWidget {
  const TeamsTab({super.key});
  @override
  State<TeamsTab> createState() => _TeamsTabState();
}

class _TeamsTabState extends State<TeamsTab> {
  final c = TextEditingController();
  String q = '';

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: TextField(
            controller: c,
            textInputAction: TextInputAction.search,
            onSubmitted: (v) => setState(() => q = v.trim()),
            decoration: InputDecoration(
              hintText: 'ابحث عن فريق (بالإنجليزية مثل Arsenal)',
              prefixIcon: const Icon(Icons.search),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
        ),
        Expanded(
          child: q.isEmpty
              ? emptyMsg('اكتب اسم الفريق ثم اضغط بحث')
              : AsyncView<List<Team>>(
                  key: ValueKey(q),
                  load: () => Api.searchTeams(q),
                  builder: (l) => l.isEmpty
                      ? emptyMsg('لا توجد نتائج')
                      : ListView.builder(
                          itemCount: l.length,
                          itemBuilder: (_, i) => TeamTile(l[i]),
                        ),
                ),
        ),
      ]);
}

class TeamTile extends StatelessWidget {
  const TeamTile(this.t, {super.key});
  final Team t;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: TeamBadge(t.badge, size: 40),
        title: Text(t.name),
        subtitle: Text([t.league, t.country].where((e) => e.isNotEmpty).join(' • ')),
        trailing: AnimatedBuilder(
          animation: Favs.i,
          builder: (_, __) => IconButton(
            icon: Icon(Favs.i.has(t.id) ? Icons.star : Icons.star_border),
            onPressed: () => Favs.i.toggle(t),
          ),
        ),
        onTap: () =>
            Navigator.push(context, MaterialPageRoute(builder: (_) => TeamPage(t))),
      );
}

// ───────────── المفضلة ─────────────
class FavsTab extends StatelessWidget {
  const FavsTab({super.key});

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Favs.i,
        builder: (_, __) => Favs.i.teams.isEmpty
            ? emptyMsg('لم تضف أي فريق للمفضلة بعد.\nابحث عن فريق وأضفه بالنجمة ⭐')
            : ListView.builder(
                itemCount: Favs.i.teams.length,
                itemBuilder: (_, i) => TeamTile(Favs.i.teams[i]),
              ),
      );
}

// ───────────── صفحة الفريق ─────────────
class TeamPage extends StatelessWidget {
  const TeamPage(this.t, {super.key});
  final Team t;

  List<Widget> _section(String title, List<Match> l) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        ),
        if (l.isEmpty)
          const Padding(padding: EdgeInsets.all(8), child: Text('لا توجد مباريات'))
        else
          for (final m in l) MatchTile(m),
      ];

  @override
  Widget build(BuildContext context) {
    final info = [t.stadium, t.country].where((e) => e.isNotEmpty).join(' • ');
    return Scaffold(
      appBar: AppBar(
        title: Text(t.name),
        actions: [
          AnimatedBuilder(
            animation: Favs.i,
            builder: (_, __) => IconButton(
              icon: Icon(Favs.i.has(t.id) ? Icons.star : Icons.star_border),
              onPressed: () => Favs.i.toggle(t),
            ),
          ),
        ],
      ),
      body: AsyncView<List<List<Match>>>(
        load: () => Future.wait([Api.teamNext(t.id), Api.teamLast(t.id)]),
        builder: (d) => ListView(padding: const EdgeInsets.all(12), children: [
          Center(child: TeamBadge(t.badge, size: 88)),
          const SizedBox(height: 8),
          Center(
              child: Text(t.name,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
          if (info.isNotEmpty) Center(child: Text(info)),
          ..._section('المباريات القادمة', d[0]),
          ..._section('آخر النتائج', d[1]),
        ]),
      ),
    );
  }
}
