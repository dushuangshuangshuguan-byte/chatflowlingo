import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:ui';
import 'dart:math';

import 'package:hive/hive.dart';
import 'package:hive_flutter/hive_flutter.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Hive.initFlutter();
  await FlowStore.I.init();
  runApp(const FlowlingoApp());
}

/// =======================
///  Flowlingo 012（在你原版基础上修改）
///  ✅ 本次修改：
///  - 修复 Flutter 3.38.5：保持使用 WidgetsBinding.instance
///  - 离开心流 Tab：仅在“正在播放”时自动暂停（不弹任何提示）
///  - IndexedStack 下：只在【心流/词库】停留才计时（离开就 stop + flush）
///  - 成就页累计子页：黄主导的黄→蓝动态渐变（蓝末端融入）+ 轻雾面磨砂
/// =======================

class FlowlingoApp extends StatelessWidget {
  const FlowlingoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Flowlingo',
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF8FAFC),
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFBAE6FD),
          secondary: const Color(0xFFFDE2E4),
          tertiary: const Color(0xFFFEF9E7),
          surface: const Color(0xFFF8FAFC),
          brightness: Brightness.light,
        ),
      ),
      home: const MainNavigation(),
    );
  }
}

/// =======================
/// Data Models
/// =======================

class WordModel {
  String text;
  String phonetic;
  String pos;
  String translation;
  int searchCount;
  String category; // 新单词/待复习/已掌握/易混淆
  DateTime lastReview;
  List<String> confusablesWith;

  WordModel({
    required this.text,
    required this.phonetic,
    required this.pos,
    required this.translation,
    this.searchCount = 1,
    this.category = "新单词",
    DateTime? lastReview,
    List<String>? confusablesWith,
  })  : lastReview = lastReview ?? DateTime.now(),
        confusablesWith = confusablesWith ?? [];

  Map<String, dynamic> toMap() => {
        "text": text,
        "phonetic": phonetic,
        "pos": pos,
        "translation": translation,
        "searchCount": searchCount,
        "category": category,
        "lastReview": lastReview.millisecondsSinceEpoch,
        "confusablesWith": confusablesWith,
      };

  static WordModel fromMap(Map m) => WordModel(
        text: (m["text"] ?? "").toString(),
        phonetic: (m["phonetic"] ?? "/.../").toString(),
        pos: (m["pos"] ?? "n.").toString(),
        translation: (m["translation"] ?? "").toString(),
        searchCount: (m["searchCount"] ?? 1) as int,
        category: (m["category"] ?? "新单词").toString(),
        lastReview: DateTime.fromMillisecondsSinceEpoch(
            (m["lastReview"] ?? DateTime.now().millisecondsSinceEpoch) as int),
        confusablesWith: ((m["confusablesWith"] ?? []) as List)
            .map((e) => e.toString())
            .toList(),
      );
}

class DailyRecord {
  int studySeconds; // 012：分钟从 seconds 计算（统一源）
  int words;
  int sentences;

  DailyRecord({this.studySeconds = 0, this.words = 0, this.sentences = 0});

  Map<String, dynamic> toMap() =>
      {"studySeconds": studySeconds, "words": words, "sentences": sentences};

  static DailyRecord fromMap(Map m) => DailyRecord(
        studySeconds: (m["studySeconds"] ?? 0) as int,
        words: (m["words"] ?? 0) as int,
        sentences: (m["sentences"] ?? 0) as int,
      );

  DailyRecord copy() =>
      DailyRecord(studySeconds: studySeconds, words: words, sentences: sentences);
}

/// =======================
/// Light Store + Hive
/// =======================

class FlowStore extends ChangeNotifier with WidgetsBindingObserver {
  static final FlowStore I = FlowStore._();
  FlowStore._();

  static const String _boxName = "flowlingo_012";
  static const String _kLexicon = "lexicon";
  static const String _kDaily = "daily";
  static const String _kFavSentences = "fav_sentences";

  late Box _box;

  // sentences（仍用内置示例）
  final List<Map<String, String>> sentences = [
    {
      "en":
          "Success is not final, failure is not fatal: it is the courage to continue that counts.",
      "cn": "成功不是终点，失败也非末日，最重要的是继续前进的勇气。"
    },
    {"en": "The only way to do great work is to love what you do.", "cn": "成就伟业的唯一途径是热爱你所做的事。"},
    {"en": "Believe you can and you're halfway there.", "cn": "相信你自己，你就已经成功了一半。"},
    {"en": "Don't watch the clock; do what it does. Keep going.", "cn": "别盯着钟表看，像它一样行动起来，勇往直前。"},
    {"en": "The future belongs to those who believe in the beauty of their dreams.", "cn": "未来属于那些相信梦想之美的人。"},
    {"en": "It does not matter how slowly you go as long as you do not stop.", "cn": "只要不停止，走得慢点也没关系。"},
    {"en": "Everything you've ever wanted is on the other side of fear.", "cn": "你所渴望的一切都在恐惧的另一边。"},
    {"en": "Opportunities don't happen. You create them.", "cn": "机会不会从天而降，是你创造了机会。"},
    {"en": "Dream big and dare to fail.", "cn": "敢于梦想，敢于失败。"},
    {"en": "Change your thoughts and you change your world.", "cn": "改变你的思想，就能改变你的世界。"},
  ];

  // 词库
  final List<WordModel> lexicon = [];

  // 每日记录：key yyyy-mm-dd
  final Map<String, DailyRecord> _daily = {};

  // 收藏句子：index set
  final Set<int> favSentences = {};

  // —— 心流播放状态 ——
  bool flowIsPlaying = false;
  int flowCurrentIdx = 0;

  // —— 学习计时（只在前台 + 心流/词库）——
  Timer? _tick;
  final Stopwatch _sw = Stopwatch();
  bool _counting = false;

  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    _box = await Hive.openBox(_boxName);

    _loadFromHive();

    if (lexicon.isEmpty) {
      lexicon.addAll([
        WordModel(
            text: "courage",
            phonetic: "/ˈkɜːrɪdʒ/",
            pos: "n.",
            translation: "勇气；胆量",
            searchCount: 5,
            category: "已掌握"),
        WordModel(
            text: "fatal",
            phonetic: "/ˈfeɪtl/",
            pos: "adj.",
            translation: "致命的；灾难性的",
            searchCount: 2,
            category: "新单词"),
        WordModel(
            text: "enthusiasm",
            phonetic: "/ɪnˈθjuːziæzəm/",
            pos: "n.",
            translation: "热情；热忱",
            searchCount: 12,
            category: "待复习"),
        WordModel(
            text: "snap",
            phonetic: "/snæp/",
            pos: "v.",
            translation: "猛咬；折断",
            searchCount: 3,
            category: "易混淆",
            confusablesWith: ["flap", "clap"]),
        WordModel(
            text: "flap",
            phonetic: "/flæp/",
            pos: "v.",
            translation: "拍打；摆动",
            searchCount: 2,
            category: "易混淆",
            confusablesWith: ["snap"]),
        WordModel(
            text: "clap",
            phonetic: "/klæp/",
            pos: "v.",
            translation: "鼓掌",
            searchCount: 1,
            category: "易混淆",
            confusablesWith: ["snap"]),
      ]);
      _persistAll();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 后台不计时 + 心流播放（后台）暂停
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      stopStudyCounting(flush: true);
      pauseFlowIfPlaying();
    }
    super.didChangeAppLifecycleState(state);
  }

  // ===== Keys / Daily =====
  String _keyOf(DateTime d) =>
      "${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}";

  DailyRecord getRecord(DateTime date) {
    final k = _keyOf(date);
    _daily.putIfAbsent(k, () => DailyRecord());
    return _daily[k]!.copy();
  }

  bool hasRecord(DateTime date) => _daily.containsKey(_keyOf(date));

  void _writeRecord(DateTime date, DailyRecord rec) {
    _daily[_keyOf(date)] = rec;
  }

  // ===== Unified stats source =====
  int todayStudySeconds() => getRecord(DateTime.now()).studySeconds;
  int todayWords() => getRecord(DateTime.now()).words;
  int todaySentences() => getRecord(DateTime.now()).sentences;

  int totalStudySeconds() =>
      _daily.values.fold<int>(0, (p, e) => p + e.studySeconds);
  int totalWords() => _daily.values.fold<int>(0, (p, e) => p + e.words);
  int totalSentences() => _daily.values.fold<int>(0, (p, e) => p + e.sentences);

  int totalDays() {
    int days = 0;
    for (final r in _daily.values) {
      if (r.studySeconds > 0 || r.words > 0 || r.sentences > 0) days++;
    }
    return max(1, days);
  }

  // ===== Study time =====
  void startStudyCounting() {
    if (_counting) return;
    _counting = true;
    _sw.start();
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {});
  }

  void stopStudyCounting({bool flush = true}) {
    if (!_counting) return;
    _counting = false;
    _sw.stop();
    if (flush) {
      final elapsed = _sw.elapsed.inSeconds;
      _sw.reset();
      if (elapsed > 0) addStudySeconds(elapsed);
    } else {
      _sw.reset();
    }
    _tick?.cancel();
    _tick = null;
  }

  void addStudySeconds(int delta) {
    if (delta <= 0) return;
    final now = DateTime.now();
    final rec = getRecord(now);
    rec.studySeconds += delta;
    _writeRecord(now, rec);
    _persistDaily();
    notifyListeners();
  }

  // ===== Accounting words/sentences =====
  void addWords(int delta) {
    if (delta <= 0) return;
    final now = DateTime.now();
    final rec = getRecord(now);
    rec.words += delta;
    _writeRecord(now, rec);
    _persistDaily();
    notifyListeners();
  }

  void addSentences(int delta) {
    if (delta <= 0) return;
    final now = DateTime.now();
    final rec = getRecord(now);
    rec.sentences += delta;
    _writeRecord(now, rec);
    _persistDaily();
    notifyListeners();
  }

  // ===== Flow playback pause rule =====
  // ✅ 只做“真正的暂停”，不做任何提示旗标（避免打扰用户）
  void pauseFlowIfPlaying() {
    if (!flowIsPlaying) return;
    flowIsPlaying = false;
    notifyListeners();
  }

  void setFlowPlaying(bool v) {
    flowIsPlaying = v;
    notifyListeners();
  }

  void setFlowIdx(int idx) {
    flowCurrentIdx = idx;
    notifyListeners();
  }

  // ===== Favorites =====
  bool isFavSentence(int idx) => favSentences.contains(idx);

  void toggleFavSentence(int idx) {
    if (favSentences.contains(idx)) {
      favSentences.remove(idx);
    } else {
      favSentences.add(idx);
    }
    _persistFav();
    notifyListeners();
  }

  // ===== Lexicon =====
  void persistLexicon() {
    _persistLexicon();
    notifyListeners();
  }

  // ===== Hive =====
  void _loadFromHive() {
    final lex = _box.get(_kLexicon);
    if (lex is List) {
      lexicon
        ..clear()
        ..addAll(lex.whereType<Map>().map((m) => WordModel.fromMap(m)));
    }

    final d = _box.get(_kDaily);
    if (d is Map) {
      _daily
        ..clear()
        ..addAll(d.map((k, v) =>
            MapEntry(k.toString(), DailyRecord.fromMap((v as Map)))));
    }

    final fav = _box.get(_kFavSentences);
    if (fav is List) {
      favSentences
        ..clear()
        ..addAll(fav.whereType<int>());
    }
  }

  void _persistAll() {
    _persistLexicon();
    _persistDaily();
    _persistFav();
  }

  void _persistLexicon() {
    _box.put(_kLexicon, lexicon.map((w) => w.toMap()).toList());
  }

  void _persistDaily() {
    _box.put(_kDaily, _daily.map((k, v) => MapEntry(k, v.toMap())));
  }

  void _persistFav() {
    _box.put(_kFavSentences, favSentences.toList());
  }
}

/// =======================
/// Main Navigation
/// =======================

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> {
  int _selectedIndex = 1;

  late final List<Widget> _pages = [
    const DiscoveryPage(),
    const FlowPlayerPage(initialReviewMode: false),
    const VocabularyPage(),
    const StatsPage(),
  ];

  @override
  void initState() {
    super.initState();

    // 这个提示不涉及“暂停”，保留你的原体验
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("提示：粘贴链接在【解析】，学习在【心流】"),
          duration: Duration(milliseconds: 1600),
          behavior: SnackBarBehavior.floating,
        ),
      );
    });

    // ✅ 初始在心流页：开始计时
    FlowStore.I.startStudyCounting();
  }

  void _handleCountingSwitch(int from, int to) {
    // IndexedStack 不 dispose 页面，所以必须在导航层控制“只在心流/词库计时”
    final bool fromCounting = (from == 1 || from == 2);
    final bool toCounting = (to == 1 || to == 2);

    if (fromCounting && !toCounting) {
      FlowStore.I.stopStudyCounting(flush: true);
    } else if (!fromCounting && toCounting) {
      FlowStore.I.startStudyCounting();
    }
    // fromCounting && toCounting：心流 <-> 词库，保持连续计时即可（不 flush）
  }

  void _onTap(int i) {
    final prev = _selectedIndex;

    // ✅ 离开心流页：仅在“正在播放”时自动暂停；不弹提示
    if (prev == 1 && i != 1 && FlowStore.I.flowIsPlaying) {
      FlowStore.I.pauseFlowIfPlaying();
    }

    // ✅ 控制计时（只在心流/词库）
    _handleCountingSwitch(prev, i);

    setState(() => _selectedIndex = i);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _selectedIndex, children: _pages),
      bottomNavigationBar: _DopamineNavBar(
        currentIndex: _selectedIndex,
        onTap: _onTap,
      ),
    );
  }
}

class _DopamineNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _DopamineNavBar({required this.currentIndex, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.90),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0EA5E9).withOpacity(0.18),
            blurRadius: 26,
            offset: const Offset(0, -8),
          ),
        ],
      ),
      child: SafeArea(
        child: BottomNavigationBar(
          currentIndex: currentIndex,
          onTap: onTap,
          selectedItemColor: const Color(0xFF0EA5E9),
          unselectedItemColor: Colors.grey.shade400,
          backgroundColor: Colors.transparent,
          type: BottomNavigationBarType.fixed,
          elevation: 0,
          selectedLabelStyle:
              const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          items: const [
            BottomNavigationBarItem(
                icon: Icon(Icons.hub_outlined),
                activeIcon: Icon(Icons.hub_rounded),
                label: '解析'),
            BottomNavigationBarItem(
                icon: Icon(Icons.play_circle_outline),
                activeIcon: Icon(Icons.play_circle_filled),
                label: '心流'),
            BottomNavigationBarItem(
                icon: Icon(Icons.book_outlined),
                activeIcon: Icon(Icons.book_rounded),
                label: '词库'),
            BottomNavigationBarItem(
                icon: Icon(Icons.emoji_events_outlined),
                activeIcon: Icon(Icons.emoji_events_rounded),
                label: '成就'),
          ],
        ),
      ),
    );
  }
}

/// =======================
/// Discovery Page（保持原版）
/// =======================

class DiscoveryPage extends StatefulWidget {
  const DiscoveryPage({super.key});

  @override
  State<DiscoveryPage> createState() => _DiscoveryPageState();
}

class _DiscoveryPageState extends State<DiscoveryPage>
    with SingleTickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  bool _parsing = false;

  late final AnimationController _bgCtl;

  @override
  void initState() {
    super.initState();
    _bgCtl =
        AnimationController(vsync: this, duration: const Duration(seconds: 8))
          ..repeat();
  }

  @override
  void dispose() {
    _bgCtl.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _showUploadDialog(BuildContext context, String type) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text("上传$type"),
        content: Text("即将打开文件选择器上传$type文件...\n（当前为模拟，实际可接入 file_picker）"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("取消")),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text("$type上传成功！（模拟）")));
            },
            child: const Text("确认上传"),
          ),
        ],
      ),
    );
  }

  Widget _buildUploadBtn(
      BuildContext context, IconData icon, String label, Color color) {
    return GestureDetector(
      onTap: () => _showUploadDialog(context, label),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.black54),
          ),
          const SizedBox(height: 8),
          Text(label,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.black54)),
        ],
      ),
    );
  }

  void _parseNow() {
    if (_controller.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text("请先粘贴链接或输入内容"),
            behavior: SnackBarBehavior.floating),
      );
      return;
    }
    setState(() => _parsing = true);
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      setState(() => _parsing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("解析成功：已生成双语心流字幕（模拟）"),
          behavior: SnackBarBehavior.floating,
          duration: Duration(milliseconds: 1400),
        ),
      );
      FlowStore.I.addStudySeconds(15);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = _bgCtl.value;
    final a = Alignment(cos(2 * pi * t), sin(2 * pi * t));
    final b = Alignment(cos(2 * pi * (t + 0.33)), sin(2 * pi * (t + 0.33)));

    return Scaffold(
      body: AnimatedBuilder(
        animation: _bgCtl,
        builder: (_, __) {
          return Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: a,
                end: b,
                colors: [
                  const Color(0xFFBAE6FD).withOpacity(0.75),
                  const Color(0xFFFDE2E4).withOpacity(0.70),
                  const Color(0xFFFEF9E7).withOpacity(0.78),
                ],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 12),
                    const Text(
                      "万物皆可心流",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF0F172A)),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      "粘贴链接或上传文件，一键生成双语课件",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: Colors.black.withOpacity(0.55),
                          fontSize: 14,
                          height: 1.4),
                    ),
                    const SizedBox(height: 26),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.72),
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.55)),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.08),
                                blurRadius: 18,
                                offset: const Offset(0, 10),
                              ),
                            ],
                          ),
                          child: Column(
                            children: [
                              TextField(
                                controller: _controller,
                                decoration: InputDecoration(
                                  hintText: "在此粘贴文章/视频链接...",
                                  prefixIcon: const Icon(Icons.link,
                                      color: Color(0xFF0EA5E9)),
                                  filled: true,
                                  fillColor: Colors.white.withOpacity(0.95),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(18),
                                    borderSide: BorderSide.none,
                                  ),
                                  contentPadding:
                                      const EdgeInsets.symmetric(
                                          vertical: 16, horizontal: 12),
                                ),
                              ),
                              const SizedBox(height: 14),
                              SizedBox(
                                height: 52,
                                width: double.infinity,
                                child: ElevatedButton(
                                  onPressed: _parsing ? null : _parseNow,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF0EA5E9),
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(18)),
                                    elevation: 0,
                                  ),
                                  child: _parsing
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white),
                                        )
                                      : const Text("立即解析",
                                          style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w900)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _buildUploadBtn(context, Icons.video_library_rounded,
                            "视频", const Color(0xFFFDE2E4)),
                        _buildUploadBtn(context, Icons.image_rounded, "图片",
                            const Color(0xFFFEF9E7)),
                        _buildUploadBtn(context, Icons.description_rounded,
                            "文档", const Color(0xFFE0F2FE)),
                        _buildUploadBtn(context, Icons.text_fields_rounded,
                            "文本", const Color(0xFFDCFCE7)),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// =======================
/// Flow Player
/// =======================

enum PlayMode { Manual, AutoPlay, AutoShadowing }

class FlowPlayerPage extends StatefulWidget {
  final bool initialReviewMode;

  const FlowPlayerPage({super.key, this.initialReviewMode = false});

  @override
  State<FlowPlayerPage> createState() => _FlowPlayerPageState();
}

class _FlowPlayerPageState extends State<FlowPlayerPage>
    with SingleTickerProviderStateMixin {
  int _currentIdx = 0;
  bool _isPlaying = false;
  bool _isRecording = false;
  int _highlightIndex = -1;
  late bool _isReviewMode;
  PlayMode _playMode = PlayMode.Manual;

  bool? _lastResult;
  bool _isRetryLoop = false;

  Timer? _timer;
  late final ScrollController _listController;

  bool _cnFirst = false;

  // 012：高亮“流动渐变”控制
  late final AnimationController _hlCtl;

  // 012：句子完成轻闪
  bool _sentenceFlash = false;

  // ✅ 关键：监听 store，一旦被“离开 tab 暂停”，这里要真正停掉 timer + UI
  void _onStoreChanged() {
    if (!FlowStore.I.flowIsPlaying && _isPlaying) {
      _resetSentenceState();
    }
  }

  @override
  void initState() {
    super.initState();
    _isReviewMode = widget.initialReviewMode;
    _listController = ScrollController();
    _hlCtl = AnimationController(vsync: this, duration: const Duration(seconds: 2))
      ..repeat();

    // ⚠️ 计时由 MainNavigation 控制（IndexedStack 不 dispose）
    FlowStore.I.addListener(_onStoreChanged);
  }

  @override
  void dispose() {
    FlowStore.I.removeListener(_onStoreChanged);
    _timer?.cancel();
    _hlCtl.dispose();
    _listController.dispose();
    super.dispose();
  }

  int get _total => FlowStore.I.sentences.length;

  void _togglePlay() {
    if (_isPlaying) {
      _resetSentenceState();
    } else {
      _playAudio();
    }
  }

  void _changeSentence(int delta) {
    final next = _currentIdx + delta;
    if (next >= 0 && next < _total) {
      _resetSentenceState();
      setState(() => _currentIdx = next);
      FlowStore.I.setFlowIdx(_currentIdx);
      _autoStartLogic();
      _scrollToItem();
    }
  }

  void _scrollToItem() {
    if (_isReviewMode && _listController.hasClients) {
      _listController.animateTo(
        _currentIdx * 142.0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeInOut,
      );
    }
  }

  void _resetSentenceState() {
    _timer?.cancel();
    setState(() {
      _isPlaying = false;
      _isRecording = false;
      _highlightIndex = -1;
      _lastResult = null;
      _isRetryLoop = false;
    });
    FlowStore.I.setFlowPlaying(false);
  }

  void _autoStartLogic() {
    if (_playMode != PlayMode.Manual) {
      _playAudio();
    }
  }

  void _flashSentenceComplete() {
    setState(() => _sentenceFlash = true);
    Future.delayed(const Duration(milliseconds: 160), () {
      if (!mounted) return;
      setState(() => _sentenceFlash = false);
    });
  }

  void _playAudio() {
    _timer?.cancel();
    setState(() {
      _isPlaying = true;
      _highlightIndex = 0;
      _isRecording = false;
      _lastResult = null;
    });
    FlowStore.I.setFlowPlaying(true);
    FlowStore.I.setFlowIdx(_currentIdx);

    final words = FlowStore.I.sentences[_currentIdx]["en"]!.split(' ');
    _timer = Timer.periodic(const Duration(milliseconds: 260), (timer) {
      if (!mounted) return timer.cancel();
      if (_highlightIndex < words.length - 1) {
        setState(() => _highlightIndex++);
      } else {
        timer.cancel();
        setState(() {
          _isPlaying = false;
          _highlightIndex = -1;
        });
        FlowStore.I.setFlowPlaying(false);

        _flashSentenceComplete();

        FlowStore.I.addStudySeconds(30);

        _onAudioComplete();
      }
    });
  }

  void _onAudioComplete() {
    if (_playMode == PlayMode.AutoPlay) {
      Future.delayed(const Duration(milliseconds: 520), () => _changeSentence(1));
    } else if (_playMode == PlayMode.AutoShadowing) {
      _startShadowing();
    }
  }

  void _startShadowing() {
    setState(() {
      _isRecording = true;
      _highlightIndex = 0;
      _lastResult = null;
    });

    final words = FlowStore.I.sentences[_currentIdx]["en"]!.split(' ');
    _timer = Timer.periodic(const Duration(milliseconds: 300), (timer) {
      if (!mounted) return timer.cancel();
      if (_highlightIndex < words.length - 1) {
        setState(() => _highlightIndex++);
      } else {
        timer.cancel();
        _evaluateRecording();
      }
    });
  }

  void _evaluateRecording() {
    final passed = _isRetryLoop ? true : (DateTime.now().second % 2 == 0);

    setState(() {
      _isRecording = false;
      _highlightIndex = -1;
      _lastResult = passed;
    });

    if (passed) {
      if (!_isRetryLoop) {
        FlowStore.I.addSentences(1);
      }
      Future.delayed(const Duration(milliseconds: 760), () => _changeSentence(1));
    } else {
      setState(() => _isRetryLoop = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("发音未通过：请重读（模拟）"),
          duration: Duration(milliseconds: 900),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Future.delayed(const Duration(milliseconds: 1150), () {
        if (mounted) _playAudio();
      });
    }
  }

  void _skipSentence() => _changeSentence(1);

  void _showDictionary(String word) {
    final cleanWord = word
        .replaceAll(RegExp(r'[.,:;!?]'), '')
        .toLowerCase()
        .trim();

    WordModel? existing;
    try {
      existing = FlowStore.I.lexicon
          .firstWhere((w) => w.text.toLowerCase() == cleanWord);
      existing.searchCount++;
      existing.lastReview = DateTime.now();
      FlowStore.I.persistLexicon();
    } catch (_) {
      existing = null;
    }

    final isNewWord = existing == null;
    if (isNewWord) {
      final newWord = WordModel(
        text: cleanWord,
        phonetic: "/.../",
        pos: "n.",
        translation: "点击查看详情",
        category: "新单词",
      );
      FlowStore.I.lexicon.insert(0, newWord);
      FlowStore.I.addWords(1);
      FlowStore.I.persistLexicon();
    }

    final themeCategory = _isReviewMode ? "新单词" : "全部";
    final displayCategory = isNewWord ? "新单词" : (existing?.category ?? "新单词");

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => _DictionaryModal(
        word: cleanWord,
        currentCategory: themeCategory,
        displayCategory: displayCategory,
        onQuickMark: (cat) {
          final w = FlowStore.I.lexicon
              .firstWhere((x) => x.text.toLowerCase() == cleanWord);
          w.category = cat;
          w.lastReview = DateTime.now();
          FlowStore.I.persistLexicon();
        },
      ),
    ).then((_) => setState(() {}));
  }

  Color get _themeColor =>
      _isReviewMode ? const Color(0xFFF472B6) : const Color(0xFF0EA5E9);
  Color get _themeBgColor =>
      _isReviewMode ? const Color(0xFFFDE2E4) : const Color(0xFFBAE6FD);
  Color get _themeDeepColor =>
      _isReviewMode ? const Color(0xFFBE185D) : const Color(0xFF0369A1);

  Widget _buildModeToggle() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.92),
          borderRadius: BorderRadius.circular(18)),
      child: Text(
        _isReviewMode ? "沉浸列表" : "心流卡片",
        style: TextStyle(
            fontSize: 13, fontWeight: FontWeight.w900, color: _themeDeepColor),
      ),
    );
  }

  Widget _buildPlayModeSelector() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.92),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 14,
              offset: const Offset(0, 8))
        ],
      ),
      child: Row(
        children: [
          _playModeBtn(PlayMode.Manual, "手动", Icons.touch_app_rounded),
          _playModeBtn(PlayMode.AutoPlay, "自动播放", Icons.playlist_play_rounded),
          _playModeBtn(PlayMode.AutoShadowing, "自动跟读", Icons.mic_rounded),
        ],
      ),
    );
  }

  Widget _playModeBtn(PlayMode mode, String label, IconData icon) {
    final isSel = _playMode == mode;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() {
            _playMode = mode;
            _resetSentenceState();
            _autoStartLogic();
          });
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSel ? _themeBgColor.withOpacity(0.75) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 16, color: isSel ? _themeDeepColor : Colors.grey),
              const SizedBox(width: 6),
              Text(label,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: isSel ? _themeDeepColor : Colors.grey)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSentenceActions() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.90),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 14,
              offset: const Offset(0, 8))
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _miniAction(
            icon: Icons.volume_up_rounded,
            label: "朗读",
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                    content: Text("英文朗读（模拟）"),
                    duration: Duration(milliseconds: 900),
                    behavior: SnackBarBehavior.floating),
              );
              FlowStore.I.addStudySeconds(15);
            },
          ),
          _miniAction(
            icon: Icons.swap_vert_rounded,
            label: _cnFirst ? "英优先" : "中优先",
            onTap: () => setState(() => _cnFirst = !_cnFirst),
          ),
          _miniAction(
            icon: _isRecording ? Icons.stop_rounded : Icons.mic_rounded,
            label: _isRecording ? "停止" : "跟读",
            onTap: () {
              if (_isRecording) {
                _resetSentenceState();
              } else {
                _startShadowing();
              }
            },
          ),
          AnimatedBuilder(
            animation: FlowStore.I,
            builder: (_, __) {
              final isFav = FlowStore.I.isFavSentence(_currentIdx);
              return _miniAction(
                icon: Icons.star_rounded,
                label: "收藏",
                colorOverride: isFav
                    ? _themeDeepColor.withOpacity(0.90)
                    : _themeDeepColor.withOpacity(0.25),
                onTap: () {
                  FlowStore.I.toggleFavSentence(_currentIdx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(isFav ? "已取消收藏（模拟）" : "已收藏本句（模拟）"),
                      duration: const Duration(milliseconds: 900),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _miniAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? colorOverride,
  }) {
    final c = colorOverride ?? _themeDeepColor.withOpacity(0.85);
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(height: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: Colors.black.withOpacity(0.55))),
        ],
      ),
    );
  }

  Widget _buildFlowCard() {
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        final v = details.primaryVelocity ?? 0;
        if (v < -900) _changeSentence(1);
        if (v > 900) _changeSentence(-1);
      },
      child: Container(
        color: Colors.transparent,
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
        child: Column(
          children: [
            const SizedBox(height: 8),
            _buildProgressHeader(),
            const SizedBox(height: 14),
            Expanded(
              child: Center(
                child:
                    _buildSentenceText(FlowStore.I.sentences[_currentIdx], true),
              ),
            ),
            const SizedBox(height: 10),
            _buildSentenceActions(),
            const SizedBox(height: 14),
            _buildFeedbackUI(),
            const SizedBox(height: 12),
            _buildPlayerBottomBar(),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.86),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withOpacity(0.65)),
          ),
          child: Text(
            "第 ${_currentIdx + 1} / $_total 句",
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: Colors.black.withOpacity(0.55)),
          ),
        ),
      ],
    );
  }

  Widget _buildPlayerBottomBar() {
    return Container(
      height: 70,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.92),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
              color: _themeColor.withOpacity(0.20),
              blurRadius: 22,
              offset: const Offset(0, 10))
        ],
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: "上一句",
            icon: const Icon(Icons.skip_previous_rounded),
            onPressed: () => _changeSentence(-1),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: GestureDetector(
              onTap: _togglePlay,
              child: Container(
                height: 54,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xFFBAE6FD).withOpacity(0.95),
                      const Color(0xFFFDE2E4).withOpacity(0.90),
                      const Color(0xFFFEF9E7).withOpacity(0.95),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Center(
                  child: Icon(
                    _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 32,
                    color: const Color(0xFF0F172A).withOpacity(0.85),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: "下一句",
            icon: const Icon(Icons.skip_next_rounded),
            onPressed: _skipSentence,
          ),
        ],
      ),
    );
  }

  Widget _buildImmersiveList() {
    return Container(
      color: const Color(0xFFFDE2E4).withOpacity(0.35),
      child: ListView.builder(
        controller: _listController,
        padding: const EdgeInsets.all(16),
        itemCount: _total,
        itemBuilder: (context, index) {
          final isActive = index == _currentIdx;
          return GestureDetector(
            onTap: () {
              if (index != _currentIdx) {
                _changeSentence(index - _currentIdx);
              } else {
                _togglePlay();
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.90),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                    color: isActive
                        ? _themeBgColor.withOpacity(0.95)
                        : Colors.transparent,
                    width: 2),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0EA5E9).withOpacity(0.10),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  )
                ],
              ),
              child: Column(
                children: [
                  _buildSentenceText(FlowStore.I.sentences[index], isActive),
                  if (isActive) ...[
                    const SizedBox(height: 12),
                    _buildSentenceActions(),
                    const SizedBox(height: 12),
                    _buildFeedbackUI(),
                    const SizedBox(height: 10),
                    _buildPlayerBottomBar(),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _flowingHighlightBg({required Widget child, required Color hlColor}) {
    return AnimatedBuilder(
      animation: _hlCtl,
      builder: (_, __) {
        final t = _hlCtl.value;
        final a = Alignment(cos(2 * pi * t), sin(2 * pi * t));
        final b = Alignment(cos(2 * pi * (t + 0.5)), sin(2 * pi * (t + 0.5)));
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            gradient: LinearGradient(
              begin: a,
              end: b,
              colors: [
                hlColor.withOpacity(0.22),
                const Color(0xFFFEF9E7).withOpacity(0.22),
                const Color(0xFFFDE2E4).withOpacity(0.20),
              ],
            ),
          ),
          child: child,
        );
      },
    );
  }

  Widget _buildSentenceText(Map<String, String> data, bool isActive) {
    final words = data["en"]!.split(' ');
    final en = data["en"]!;
    final cn = data["cn"]!;

    final top = _cnFirst ? cn : en;
    final bottom = _cnFirst ? en : cn;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 160),
      opacity: _sentenceFlash ? 0.85 : 1.0,
      child: Column(
        children: [
          if (_cnFirst)
            Text(
              top,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 18,
                  height: 1.5,
                  color: Colors.black.withOpacity(0.85),
                  fontWeight:
                      isActive ? FontWeight.w800 : FontWeight.w600),
            )
          else
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: List.generate(words.length, (i) {
                final isHighlighted = isActive && _highlightIndex == i;
                final hlColor = _isRecording
                    ? const Color(0xFFF472B6)
                    : const Color(0xFF0EA5E9);

                final wordWidget = Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    words[i],
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: isHighlighted
                          ? FontWeight.w900
                          : (isActive
                              ? FontWeight.w800
                              : FontWeight.normal),
                      color: isHighlighted ? hlColor : Colors.black87,
                    ),
                  ),
                );

                return GestureDetector(
                  onTap: () => _showDictionary(words[i]),
                  child: AnimatedScale(
                    scale: isHighlighted ? 1.06 : 1.0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.elasticOut,
                    child: isHighlighted
                        ? _flowingHighlightBg(child: wordWidget, hlColor: hlColor)
                        : Container(
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10)),
                            child: wordWidget),
                  ),
                );
              }),
            ),
          const SizedBox(height: 12),
          Text(
            bottom,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 15,
                color: Colors.black.withOpacity(0.45),
                height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _buildFeedbackUI() {
    if (_isRecording) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.mic_rounded, color: Color(0xFFF472B6)),
          const SizedBox(width: 8),
          const Text("请跟读...",
              style: TextStyle(
                  color: Color(0xFFF472B6), fontWeight: FontWeight.w900)),
          const SizedBox(width: 10),
          _pulseBar(const Color(0xFFF472B6), 12),
          const SizedBox(width: 4),
          _pulseBar(const Color(0xFFF472B6), 18),
          const SizedBox(width: 4),
          _pulseBar(const Color(0xFFF472B6), 12),
        ],
      );
    }
    if (_lastResult == true) {
      return const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.check_circle_rounded, color: Color(0xFF10B981)),
          SizedBox(width: 8),
          Text("Perfect! 下一句...",
              style: TextStyle(
                  color: Color(0xFF10B981), fontWeight: FontWeight.w900)),
        ],
      );
    }
    if (_lastResult == false) {
      return const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.cancel_rounded, color: Color(0xFFF59E0B)),
          SizedBox(width: 8),
          Text("未通过，请重试",
              style: TextStyle(
                  color: Color(0xFFF59E0B), fontWeight: FontWeight.w900)),
        ],
      );
    }
    return const SizedBox(height: 18);
  }

  Widget _pulseBar(Color c, double h) {
    return Container(
      width: 4,
      height: h,
      decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(4)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bg = _isReviewMode
        ? const Color(0xFFFDE2E4).withOpacity(0.35)
        : const Color(0xFFF0F9FF);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: _buildModeToggle(),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: "切换显示模式",
            icon: Icon(
                _isReviewMode ? Icons.view_carousel_rounded : Icons.list_alt_rounded,
                color: _themeDeepColor),
            onPressed: () => setState(() => _isReviewMode = !_isReviewMode),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildPlayModeSelector(),
          Expanded(child: _isReviewMode ? _buildImmersiveList() : _buildFlowCard()),
        ],
      ),
    );
  }
}

/// =======================
/// Dictionary Modal
/// =======================

class _DictionaryModal extends StatelessWidget {
  final String word;
  final String currentCategory;
  final String displayCategory;
  final ValueChanged<String>? onQuickMark;

  const _DictionaryModal({
    required this.word,
    required this.currentCategory,
    required this.displayCategory,
    this.onQuickMark,
  });

  static const Map<String, Color> _accentColors = {
    "全部": Color(0xFF0369A1),
    "新单词": Color(0xFFBE185D),
    "待复习": Color(0xFFB45309),
    "已掌握": Color(0xFF0369A1),
    "易混淆": Color(0xFF166534),
  };

  static const Map<String, Color> _lightBgColors = {
    "全部": Color(0xFFF0F9FF),
    "新单词": Color(0xFFFDE2E4),
    "待复习": Color(0xFFFEFCE8),
    "已掌握": Color(0xFFF0F9FF),
    "易混淆": Color(0xFFDCFCE7),
  };

  Color get _accent => _accentColors[currentCategory] ?? const Color(0xFF0EA5E9);
  Color get _lightBg => _lightBgColors[currentCategory] ?? const Color(0xFFF0F9FF);

  @override
  Widget build(BuildContext context) {
    final WordModel wordData = FlowStore.I.lexicon.firstWhere(
      (w) => w.text.toLowerCase() == word.toLowerCase(),
      orElse: () => WordModel(
        text: word,
        phonetic: "/.../",
        pos: "n.",
        translation: "加载中...",
      ),
    );

    final quicks = _quickOptionsFor(wordData.category);

    return GestureDetector(
      onTap: () => Navigator.pop(context),
      child: Scaffold(
        backgroundColor: Colors.black.withOpacity(0.35),
        body: Center(
          child: GestureDetector(
            onTap: () {},
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  width: min(MediaQuery.of(context).size.width * 0.86, 520),
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.92),
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: _accent.withOpacity(0.25),
                        blurRadius: 26,
                        offset: const Offset(0, 12),
                      ),
                    ],
                    border: Border.all(color: Colors.white.withOpacity(0.6)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 52,
                          height: 4,
                          decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.10),
                              borderRadius: BorderRadius.circular(3)),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Text(
                            wordData.text,
                            style: const TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF0F172A)),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: () {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text("发音播放（模拟）"),
                                    duration: Duration(milliseconds: 900),
                                    behavior: SnackBarBehavior.floating),
                              );
                              FlowStore.I.addStudySeconds(5);
                            },
                            child: Icon(Icons.volume_up_rounded,
                                color: _accent, size: 26),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                                color: _lightBg,
                                borderRadius: BorderRadius.circular(14)),
                            child: Text(wordData.pos,
                                style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    color: _accent)),
                          ),
                          const SizedBox(width: 12),
                          Text(wordData.phonetic,
                              style: TextStyle(
                                  fontSize: 16,
                                  color: Colors.black.withOpacity(0.45),
                                  fontWeight: FontWeight.w700)),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text("释义",
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                              color: Colors.black.withOpacity(0.40))),
                      const SizedBox(height: 6),
                      Text(wordData.translation,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w700)),
                      if (wordData.confusablesWith.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Text("易混淆",
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                                color: Colors.black.withOpacity(0.40))),
                        const SizedBox(height: 6),
                        Text(wordData.confusablesWith.join(" ↔ "),
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                color: _accent)),
                      ],
                      const SizedBox(height: 14),
                      Text("例句",
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                              color: Colors.black.withOpacity(0.40))),
                      const SizedBox(height: 6),
                      Text(
                        "This is a sample sentence for ${wordData.text}.",
                        style: const TextStyle(
                            fontSize: 14,
                            fontStyle: FontStyle.italic,
                            color: Color(0xFF334155),
                            height: 1.4),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: quicks
                            .map((label) => _chip(
                                  context,
                                  label,
                                  _chipBg(label),
                                  _chipFg(label),
                                ))
                            .toList(),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: _lightBg,
                            borderRadius: BorderRadius.circular(18)),
                        child: Row(
                          children: [
                            Icon(Icons.bookmark_added_rounded,
                                color: _accent, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                "已收录至「$displayCategory」｜查词次数：${wordData.searchCount}",
                                style: TextStyle(
                                    color: _accent, fontWeight: FontWeight.w900),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<String> _quickOptionsFor(String category) {
    switch (category) {
      case "新单词":
        return ["待复习", "已掌握"];
      case "待复习":
        return ["已掌握", "易混淆"];
      case "已掌握":
        return ["待复习", "易混淆"];
      case "易混淆":
        return ["待复习", "已掌握"];
      default:
        return ["待复习", "已掌握"];
    }
  }

  Color _chipBg(String label) {
    switch (label) {
      case "待复习":
        return const Color(0xFFFEF9E7);
      case "已掌握":
        return const Color(0xFFE0F2FE);
      case "易混淆":
        return const Color(0xFFDCFCE7);
      default:
        return const Color(0xFFF1F5F9);
    }
  }

  Color _chipFg(String label) {
    switch (label) {
      case "待复习":
        return const Color(0xFFB45309);
      case "已掌握":
        return const Color(0xFF0369A1);
      case "易混淆":
        return const Color(0xFF166534);
      default:
        return const Color(0xFF334155);
    }
  }

  Widget _chip(BuildContext context, String label, Color bg, Color fg) {
    return GestureDetector(
      onTap: () {
        onQuickMark?.call(label);
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text("已标记：$label"),
              duration: const Duration(milliseconds: 900),
              behavior: SnackBarBehavior.floating),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: bg.withOpacity(0.80),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: bg.withOpacity(0.90)),
        ),
        child:
            Text(label, style: TextStyle(fontWeight: FontWeight.w900, color: fg)),
      ),
    );
  }
}

/// =======================
/// Vocabulary Page（保留原版；计时由导航层控制，所以这里不 start/stop）
/// =======================

class VocabularyPage extends StatefulWidget {
  const VocabularyPage({super.key});

  @override
  State<VocabularyPage> createState() => _VocabularyPageState();
}

enum VocabSort { bySearchCount, byRecent }

class _VocabularyPageState extends State<VocabularyPage> {
  String _activeTab = "全部";
  static const List<String> _tabs = ["全部", "新单词", "待复习", "已掌握", "易混淆"];

  final TextEditingController _searchCtl = TextEditingController();
  String _query = "";
  VocabSort _sort = VocabSort.bySearchCount;

  final Map<String, Color> _categoryColors = {
    "全部": const Color(0xFFBAE6FD),
    "新单词": const Color(0xFFFDE2E4),
    "待复习": const Color(0xFFFEF9E7),
    "已掌握": const Color(0xFFE0F2FE),
    "易混淆": const Color(0xFFDCFCE7),
  };

  final Map<String, Color> _textColors = {
    "全部": const Color(0xFF0369A1),
    "新单词": const Color(0xFFBE185D),
    "待复习": const Color(0xFFB45309),
    "已掌握": const Color(0xFF0369A1),
    "易混淆": const Color(0xFF166534),
  };

  @override
  void initState() {
    super.initState();
    // ✅ 计时交给 MainNavigation 控制（IndexedStack 不 dispose）
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  List<WordModel> get _filteredAndSortedList {
    final q = _query.trim().toLowerCase();

    var list = _activeTab == "全部"
        ? FlowStore.I.lexicon
        : FlowStore.I.lexicon.where((w) => w.category == _activeTab).toList();

    if (q.isNotEmpty) {
      list = list.where((w) {
        final a = w.text.toLowerCase().contains(q);
        final b = w.translation.toLowerCase().contains(q);
        return a || b;
      }).toList();
    }

    if (_sort == VocabSort.bySearchCount) {
      list.sort((a, b) => b.searchCount.compareTo(a.searchCount));
    } else {
      list.sort((a, b) => b.lastReview.compareTo(a.lastReview));
    }
    return list;
  }

  void _quickMark(WordModel w, String category) {
    setState(() {
      w.category = category;
      w.lastReview = DateTime.now();
      FlowStore.I.persistLexicon();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text("已标记：${w.text} → $category"),
          duration: const Duration(milliseconds: 900),
          behavior: SnackBarBehavior.floating),
    );
  }

  List<String> _quickOptionsFor(String category) {
    switch (category) {
      case "新单词":
        return ["待复习", "已掌握"];
      case "待复习":
        return ["已掌握", "易混淆"];
      case "已掌握":
        return ["待复习", "易混淆"];
      case "易混淆":
        return ["待复习", "已掌握"];
      default:
        return ["待复习", "已掌握"];
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFEF9E7),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFFFDE7), Color(0xFFFEF9E7)],
          ),
        ),
        child: Column(
          children: [
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                child: Row(
                  children: [
                    Text("记忆宝库",
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: Colors.grey.shade900)),
                    const Spacer(),
                    _sortPill(),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: TextField(
                  controller: _searchCtl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: "搜索单词 / 释义",
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _searchCtl.clear();
                              setState(() => _query = "");
                            },
                          ),
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.95),
                    border: InputBorder.none,
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Row(
                children: _tabs.map((t) {
                  final isSel = _activeTab == t;
                  final count = t == "全部"
                      ? FlowStore.I.lexicon.length
                      : FlowStore.I.lexicon.where((w) => w.category == t).length;
                  final bgColor = _categoryColors[t] ?? Colors.grey;
                  final txtColor = _textColors[t] ?? Colors.black54;

                  return Expanded(
                    child: GestureDetector(
                      onTap: () => setState(() => _activeTab = t),
                      child: Container(
                        margin: const EdgeInsets.only(right: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        decoration: BoxDecoration(
                          color: isSel ? bgColor : Colors.white.withOpacity(0.90),
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: isSel
                              ? [
                                  BoxShadow(
                                      color: bgColor.withOpacity(0.25),
                                      blurRadius: 10,
                                      offset: const Offset(0, 6))
                                ]
                              : null,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                t,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 12,
                                    color: isSel ? txtColor : Colors.black54),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.55),
                                  borderRadius: BorderRadius.circular(999)),
                              child: Text("$count",
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      color: txtColor.withOpacity(0.85))),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                itemCount: _filteredAndSortedList.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (context, index) {
                  final w = _filteredAndSortedList[index];
                  final categoryColor =
                      _categoryColors[w.category] ?? const Color(0xFF0EA5E9);
                  final categoryTextColor =
                      _textColors[w.category] ?? const Color(0xFF0EA5E9);

                  final quicks = _quickOptionsFor(w.category);

                  return GestureDetector(
                    onTap: () => showDialog(
                      context: context,
                      barrierDismissible: true,
                      builder: (_) => _DictionaryModal(
                        word: w.text,
                        currentCategory: w.category,
                        displayCategory: w.category,
                        onQuickMark: (cat) => setState(() {
                          w.category = cat;
                          w.lastReview = DateTime.now();
                          FlowStore.I.persistLexicon();
                        }),
                      ),
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.96),
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [
                          BoxShadow(
                              color: Colors.black.withOpacity(0.05),
                              blurRadius: 16,
                              offset: const Offset(0, 8))
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(w.text,
                                  style: const TextStyle(
                                      fontSize: 20, fontWeight: FontWeight.w900)),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                    color: const Color(0xFFF1F5F9),
                                    borderRadius: BorderRadius.circular(10)),
                                child: Text(w.pos,
                                    style: const TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey,
                                        fontWeight: FontWeight.w900)),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                    color: categoryColor.withOpacity(0.18),
                                    borderRadius: BorderRadius.circular(14)),
                                child: Text(w.category,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: categoryTextColor,
                                        fontWeight: FontWeight.w900)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Text(w.phonetic,
                                  style: TextStyle(
                                      color: Colors.grey.shade600,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(w.translation,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 15, fontWeight: FontWeight.w700)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Text("查词 ${w.searchCount} 次",
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.black.withOpacity(0.45),
                                      fontWeight: FontWeight.w700)),
                              if (w.confusablesWith.isNotEmpty) ...[
                                const Spacer(),
                                Text(
                                  w.confusablesWith.join(" ↔ "),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w900,
                                      color: categoryTextColor.withOpacity(0.90)),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: _quickBtn(
                                  label: quicks[0],
                                  bg: _chipBg(quicks[0]),
                                  fg: _chipFg(quicks[0]),
                                  onTap: () => _quickMark(w, quicks[0]),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _quickBtn(
                                  label: quicks[1],
                                  bg: _chipBg(quicks[1]),
                                  fg: _chipFg(quicks[1]),
                                  onTap: () => _quickMark(w, quicks[1]),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            )
          ],
        ),
      ),
    );
  }

  Color _chipBg(String label) {
    switch (label) {
      case "待复习":
        return const Color(0xFFFEF9E7);
      case "已掌握":
        return const Color(0xFFE0F2FE);
      case "易混淆":
        return const Color(0xFFDCFCE7);
      default:
        return const Color(0xFFF1F5F9);
    }
  }

  Color _chipFg(String label) {
    switch (label) {
      case "待复习":
        return const Color(0xFFB45309);
      case "已掌握":
        return const Color(0xFF0369A1);
      case "易混淆":
        return const Color(0xFF166534);
      default:
        return const Color(0xFF334155);
    }
  }

  Widget _sortPill() {
    final label = _sort == VocabSort.bySearchCount ? "按查词" : "按最近";
    return GestureDetector(
      onTap: () {
        setState(() => _sort =
            _sort == VocabSort.bySearchCount ? VocabSort.byRecent : VocabSort.bySearchCount);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.92),
          borderRadius: BorderRadius.circular(999),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 12,
                offset: const Offset(0, 8))
          ],
        ),
        child: Row(
          children: [
            Text(label,
                style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: Colors.black.withOpacity(0.6),
                    fontSize: 12)),
            const SizedBox(width: 6),
            Icon(Icons.swap_vert_rounded,
                size: 16, color: Colors.black.withOpacity(0.5)),
          ],
        ),
      ),
    );
  }

  Widget _quickBtn(
      {required String label,
      required Color bg,
      required Color fg,
      required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 42,
        decoration: BoxDecoration(
          color: bg.withOpacity(0.90),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: bg.withOpacity(0.95)),
        ),
        child: Center(
          child: Text(label,
              style: TextStyle(fontWeight: FontWeight.w900, color: fg)),
        ),
      ),
    );
  }
}

/// =======================
/// Stats Page（累计页：黄主导黄→蓝 + 雾面）
/// =======================

class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage>
    with SingleTickerProviderStateMixin {
  int _selectedTab = 0;
  DateTime _selectedDate = DateTime.now();
  DateTime _focusedMonth = DateTime.now();

  late final AnimationController _bgCtl;

  final List<String> _tabTitles = ["今日", "累计", "日历"];

  @override
  void initState() {
    super.initState();
    _bgCtl =
        AnimationController(vsync: this, duration: const Duration(seconds: 10))
          ..repeat();
  }

  @override
  void dispose() {
    _bgCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tab = _selectedTab;

    // 子页色系：今日=粉黄、累计=黄蓝、日历=蓝粉（连贯）
    final Color c0 = tab == 0
        ? const Color(0xFFFDE2E4) // 粉
        : tab == 1
            ? const Color(0xFFFEF9E7) // 黄（累计主色）
            : const Color(0xFFBAE6FD); // 蓝

    final Color c1 = tab == 0
        ? const Color(0xFFFEF9E7) // 黄
        : tab == 1
            ? const Color(0xFFBAE6FD) // 蓝（累计末端融入）
            : const Color(0xFFFDE2E4); // 粉

    final Color bridge = Color.lerp(c0, c1, 0.5)!;

    final bool isTotal = tab == 1;

    return Scaffold(
      backgroundColor: bridge.withOpacity(0.28),
      body: AnimatedBuilder(
        animation: _bgCtl,
        builder: (_, __) {
          final t = _bgCtl.value;

          // 更柔的动态：避免蓝色“抢主导”
          final wobble = sin(2 * pi * t) * 0.18;
          final wobble2 = cos(2 * pi * t) * 0.18;
          final a = Alignment(-1.0 + wobble, -1.0 + wobble2);
          final b = Alignment(1.0 + wobble2, 1.0 + wobble);

          // ✅ 累计页更黄主导：黄占大头，蓝只在末端融入
          final List<Color> colors = isTotal
              ? [
                  c0.withOpacity(0.95), // 黄强
                  c0.withOpacity(0.82), // 黄延伸
                  bridge.withOpacity(0.52), // 过渡
                  c1.withOpacity(0.30), // 蓝末端融入
                ]
              : [
                  c0.withOpacity(0.58),
                  bridge.withOpacity(0.48),
                  c1.withOpacity(0.62),
                ];

          final List<double>? stops = isTotal ? const [0.0, 0.62, 0.84, 1.0] : null;

          return Stack(
            children: [
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: a,
                      end: b,
                      colors: colors,
                      stops: stops,
                    ),
                  ),
                ),
              ),

              // ✅ 雾面磨砂：累计页稍强一点
              Positioned.fill(
                child: BackdropFilter(
                  filter: ImageFilter.blur(
                    sigmaX: isTotal ? 10 : 8,
                    sigmaY: isTotal ? 10 : 8,
                  ),
                  child: Container(
                    color: Colors.white.withOpacity(isTotal ? 0.10 : 0.08),
                  ),
                ),
              ),

              Column(
                children: [
                  SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
                      child: Row(
                        children: [
                          const Text(
                            "成长足迹",
                            style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF0F172A)),
                          ),
                          const Spacer(),
                          _tabSwitch(),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: IndexedStack(
                      index: _selectedTab,
                      children: [
                        _buildTodayView(),
                        _buildTotalView(),
                        _buildCalendarView(),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _tabSwitch() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.85),
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 14,
              offset: const Offset(0, 8))
        ],
      ),
      child: Row(
        children: _tabTitles.asMap().entries.map((e) {
          final i = e.key;
          final title = e.value;
          final isSel = _selectedTab == i;

          final pillBg = i == 0
              ? const Color(0xFFFDE2E4)
              : i == 1
                  ? const Color(0xFFFEF9E7)
                  : const Color(0xFFE0F2FE);

          final pillFg = i == 0
              ? const Color(0xFFBE185D)
              : i == 1
                  ? const Color(0xFFB45309)
                  : const Color(0xFF0369A1);

          return GestureDetector(
            onTap: () => setState(() => _selectedTab = i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: isSel ? pillBg.withOpacity(0.90) : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                title,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: isSel ? pillFg : Colors.black.withOpacity(0.45)),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _gridCell({
    required String big,
    required String small,
    required Color bg,
    required Color fg,
    VoidCallback? onTap,
  }) {
    final child = Container(
      height: 92,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: bg.withOpacity(0.85),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withOpacity(0.65)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 16,
              offset: const Offset(0, 10))
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(big, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: fg)),
          const Spacer(),
          Text(small,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: fg.withOpacity(0.75))),
        ],
      ),
    );

    if (onTap == null) return child;
    return GestureDetector(onTap: onTap, child: child);
  }

  int _minutesFromSeconds(int seconds, {bool ceil = true}) {
    if (seconds <= 0) return 0;
    return ceil ? ((seconds + 59) ~/ 60) : (seconds ~/ 60);
  }

  Widget _buildTodayView() {
    final sec = FlowStore.I.todayStudySeconds();
    final minutes = _minutesFromSeconds(sec, ceil: true);
    final words = FlowStore.I.todayWords();
    final sentences = FlowStore.I.todaySentences();
    final streak = _calcStreak();

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("今天，你已经完成：",
              style: TextStyle(fontWeight: FontWeight.w900, color: Colors.black.withOpacity(0.55))),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _gridCell(
                  big: "$minutes",
                  small: "今日学习 · 分钟",
                  bg: const Color(0xFFBAE6FD),
                  fg: const Color(0xFF0369A1),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _gridCell(
                  big: "$streak",
                  small: "连续学习 · 天",
                  bg: const Color(0xFFFEF9E7),
                  fg: const Color(0xFFB45309),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _gridCell(
                  big: "$sentences",
                  small: "今日跟读 · 句子(条)",
                  bg: const Color(0xFFDCFCE7),
                  fg: const Color(0xFF166534),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const FlowPlayerPage(initialReviewMode: true))),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _gridCell(
                  big: "$words",
                  small: "今日学习 · 单词(个)",
                  bg: const Color(0xFFFDE2E4),
                  fg: const Color(0xFFBE185D),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const VocabularyPage())),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _softHintCard("小提示：心流播放/词库停留会自动计入学习时间；查新词 +1 单词，跟读通过 +1 句子（均为模拟计账，可后续替换真实规则）"),
        ],
      ),
    );
  }

  Widget _buildTotalView() {
    final totalSec = FlowStore.I.totalStudySeconds();
    final hours = totalSec / 3600.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("你的累计成长：",
              style: TextStyle(fontWeight: FontWeight.w900, color: Colors.black.withOpacity(0.55))),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _gridCell(
                  big: "${FlowStore.I.totalDays()}",
                  small: "累计学习 · 天",
                  bg: const Color(0xFFBAE6FD),
                  fg: const Color(0xFF0369A1),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _gridCell(
                  big: hours.toStringAsFixed(1),
                  small: "累计学习 · 小时",
                  bg: const Color(0xFFFEF9E7),
                  fg: const Color(0xFFB45309),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _gridCell(
                  big: "${FlowStore.I.totalWords()}",
                  small: "累计学习 · 单词(个)",
                  bg: const Color(0xFFFDE2E4),
                  fg: const Color(0xFFBE185D),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const VocabularyPage())),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _gridCell(
                  big: "${FlowStore.I.totalSentences()}",
                  small: "累计跟读 · 句子(条)",
                  bg: const Color(0xFFDCFCE7),
                  fg: const Color(0xFF166534),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const FlowPlayerPage(initialReviewMode: true))),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _softHintCard("累计页：去图标、田字格、数字为主，让页面更高级、更耐看。"),
        ],
      ),
    );
  }

  Widget _buildCalendarView() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _monthBtn(
                icon: Icons.chevron_left_rounded,
                onTap: () => setState(() =>
                    _focusedMonth = DateTime(_focusedMonth.year, _focusedMonth.month - 1)),
              ),
              Text(
                "${_focusedMonth.year}年 ${_focusedMonth.month}月",
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF0F172A)),
              ),
              _monthBtn(
                icon: Icons.chevron_right_rounded,
                onTap: () => setState(() =>
                    _focusedMonth = DateTime(_focusedMonth.year, _focusedMonth.month + 1)),
              ),
            ],
          ),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: 42,
            itemBuilder: (context, index) {
              final firstDayOfMonth = DateTime(_focusedMonth.year, _focusedMonth.month, 1);
              final weekday = firstDayOfMonth.weekday % 7;
              final day = index - weekday + 1;
              final lastDay = DateTime(_focusedMonth.year, _focusedMonth.month + 1, 0).day;
              if (day < 1 || day > lastDay) return const SizedBox();

              final date = DateTime(_focusedMonth.year, _focusedMonth.month, day);
              final isToday = _sameDate(date, DateTime.now());
              final isSelected = _sameDate(date, _selectedDate);

              final hasData = FlowStore.I.hasRecord(date) || isToday;

              return GestureDetector(
                onTap: () => setState(() => _selectedDate = date),
                child: Container(
                  decoration: BoxDecoration(
                    color: isSelected ? const Color(0xFFBAE6FD).withOpacity(0.80) : Colors.white.withOpacity(0.88),
                    borderRadius: BorderRadius.circular(16),
                    border: isToday ? Border.all(color: const Color(0xFF0EA5E9), width: 2.5) : null,
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 10, offset: const Offset(0, 8))],
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Text(
                        "$day",
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
                          color: isSelected ? const Color(0xFF0369A1) : Colors.black.withOpacity(0.80),
                        ),
                      ),
                      if (hasData)
                        Positioned(
                          bottom: 8,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0EA5E9).withOpacity(0.90),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
          child: _calendarDetailCard(_selectedDate),
        ),
      ],
    );
  }

  Widget _calendarDetailCard(DateTime date) {
    final rec = FlowStore.I.getRecord(date);

    final title = "${date.year}年${date.month}月${date.day}日";
    final minutes = _minutesFromSeconds(rec.studySeconds, ceil: true);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.92),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 18, offset: const Offset(0, 10))],
        border: Border.all(color: Colors.white.withOpacity(0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Color(0xFF0F172A))),
          const SizedBox(height: 12),
          _simpleLine("学习", "$minutes 分钟"),
          const SizedBox(height: 8),
          _tapLine(
            left: "单词",
            right: "${rec.words} 个",
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const VocabularyPage())),
          ),
          const SizedBox(height: 8),
          _tapLine(
            left: "句子",
            right: "${rec.sentences} 条",
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FlowPlayerPage(initialReviewMode: true))),
          ),
        ],
      ),
    );
  }

  Widget _simpleLine(String left, String right) {
    return Row(
      children: [
        Text(left, style: TextStyle(fontWeight: FontWeight.w900, color: Colors.black.withOpacity(0.55))),
        const Spacer(),
        Text(right, style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFF0F172A))),
      ],
    );
  }

  Widget _tapLine({required String left, required String right, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Row(
        children: [
          Text(left, style: TextStyle(fontWeight: FontWeight.w900, color: Colors.black.withOpacity(0.55))),
          const Spacer(),
          Text(right, style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFF0F172A))),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, size: 18, color: Colors.black.withOpacity(0.35)),
        ],
      ),
    );
  }

  Widget _monthBtn({required IconData icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.85),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 14, offset: const Offset(0, 8))],
        ),
        child: Icon(icon, color: const Color(0xFF0EA5E9)),
      ),
    );
  }

  bool _sameDate(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  int _calcStreak() {
    int streak = 0;
    DateTime d = DateTime.now();
    for (int i = 0; i < 365; i++) {
      final rec = FlowStore.I.getRecord(d);
      final has = (rec.studySeconds > 0 || rec.words > 0 || rec.sentences > 0);
      if (!has) break;
      streak++;
      d = d.subtract(const Duration(days: 1));
    }
    return max(0, streak);
  }

  Widget _softHintCard(String text) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.65),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withOpacity(0.60)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, height: 1.4, color: Colors.black.withOpacity(0.55), fontWeight: FontWeight.w700),
      ),
    );
  }
}
