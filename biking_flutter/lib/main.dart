import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_fit_decoder/dart_fit_decoder.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'llm/llm_config.dart';
part 'llm/section11_protocol.dart';
part 'llm/section11_coach_service.dart';

void main() {
  runApp(const BikingAgentBootstrap());
}

class BikingAgentBootstrap extends StatefulWidget {
  const BikingAgentBootstrap({super.key});

  @override
  State<BikingAgentBootstrap> createState() => _BikingAgentBootstrapState();
}

class _BikingAgentBootstrapState extends State<BikingAgentBootstrap> {
  late final AppStore store;

  @override
  void initState() {
    super.initState();
    store = AppStore()..load();
  }

  @override
  Widget build(BuildContext context) {
    return AppStoreScope(
      notifier: store,
      child: MaterialApp(
        title: '骑行助手',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          scaffoldBackgroundColor: AppColors.pageBackground,
          colorScheme: ColorScheme.fromSeed(
            seedColor: AppColors.accentOrange,
            primary: AppColors.accentOrange,
            surface: Colors.white,
          ),
          appBarTheme: const AppBarTheme(
            backgroundColor: AppColors.pageBackground,
            foregroundColor: AppColors.primaryInk,
            elevation: 0,
            centerTitle: false,
          ),
          navigationBarTheme: const NavigationBarThemeData(
            indicatorColor: Color(0xFFFFE4D6),
            labelTextStyle: WidgetStatePropertyAll(
              TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
        home: const RootTabScreen(),
      ),
    );
  }
}

class AppStoreScope extends InheritedNotifier<AppStore> {
  const AppStoreScope({
    super.key,
    required super.notifier,
    required super.child,
  });

  static AppStore of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppStoreScope>();
    assert(scope != null, '未找到 AppStoreScope');
    return scope!.notifier!;
  }
}

class AppStore extends ChangeNotifier {
  static const _profileStorageKey = 'biking_agent.profile';
  static const _ridesStorageKey = 'biking_agent.rides';
  static const _homeAiReportStorageKey = 'biking_agent.home_ai_report';

  AppStore()
      : _profile = UserProfile.defaults(),
        _rides = List<RideAnalysis>.from(MockRideStore.analyses);

  UserProfile _profile;
  final List<RideAnalysis> _rides;
  HomeAiReport? _homeAiReport;
  bool _isRefreshingHomeAiReport = false;
  String? _homeAiReportError;
  final SharedPreferencesAsync _preferences = SharedPreferencesAsync();

  UserProfile get profile => _profile;
  List<RideAnalysis> get rides => List.unmodifiable(_rides);
  HomeAiReport? get homeAiReport => _homeAiReport;
  bool get isRefreshingHomeAiReport => _isRefreshingHomeAiReport;
  String? get homeAiReportError => _homeAiReportError;

  Future<void> load() async {
    try {
      final storedProfile = await _preferences.getString(_profileStorageKey);
      final storedRides = await _preferences.getString(_ridesStorageKey);
      final storedHomeAiReport = await _preferences.getString(
        _homeAiReportStorageKey,
      );

      if (storedProfile != null && storedProfile.isNotEmpty) {
        _profile = UserProfile.fromJson(
          jsonDecode(storedProfile) as Map<String, dynamic>,
        );
      }

      if (storedRides != null && storedRides.isNotEmpty) {
        final decoded = jsonDecode(storedRides) as List<dynamic>;
        _rides
          ..clear()
          ..addAll(
            decoded.map(
              (item) => RideAnalysis.fromJson(item as Map<String, dynamic>),
            ),
          );
      }

      if (storedHomeAiReport != null && storedHomeAiReport.isNotEmpty) {
        _homeAiReport = HomeAiReport.fromJson(
          jsonDecode(storedHomeAiReport) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      _profile = UserProfile.defaults();
      _rides
        ..clear()
        ..addAll(MockRideStore.analyses);
      _homeAiReport = null;
    }

    notifyListeners();

    if (_shouldRefreshHomeAiReport()) {
      unawaited(refreshHomeAiReport());
    }
  }

  HomeDashboard get dashboard {
    final recentRides = _rides.take(math.min(3, _rides.length)).toList();
    final latestRide = _rides.isNotEmpty ? _rides.first : MockRideStore.analyses.first;

    return HomeDashboard(
      weeklyProgress: WeeklyProgress(
        currentKilometers: recentRides.fold<double>(
          0,
          (sum, ride) => sum + ride.distanceKilometers,
        ),
        goalKilometers: _profile.weeklyTrainingGoalKilometers,
      ),
      latestRide: latestRide,
      recentRides: recentRides,
    );
  }

  RideAnalysis rideById(int id) {
    return _rides.firstWhere((ride) => ride.id == id);
  }

  void updateProfile(UserProfile profile) {
    _profile = profile;
    _persist();
    notifyListeners();
    if (_rides.isNotEmpty && profile.llmSettings.apiKey.trim().isNotEmpty) {
      unawaited(refreshHomeAiReport(force: true));
    }
  }

  void updateRideTitle(int rideId, String? title) {
    final normalized = title?.trim();
    final index = _rides.indexWhere((ride) => ride.id == rideId);
    if (index == -1) {
      return;
    }

    _rides[index] = _rides[index].copyWith(
      userTitle: normalized == null || normalized.isEmpty ? null : normalized,
    );
    _persist();
    notifyListeners();
  }

  Future<String?> importRideFromPicker() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['fit'],
      withData: true,
      allowMultiple: false,
    );

    if (result == null || result.files.isEmpty) {
      return null;
    }

    final file = result.files.single;
    final bytes = file.bytes;
    if (bytes == null) {
      return '无法读取所选 FIT 文件。';
    }

    try {
      final nextId = (_rides.map((ride) => ride.id).fold<int>(0, math.max)) + 1;
      final importedRide = FITImportService.parse(
        bytes: bytes,
        rideId: nextId,
        fileName: file.name,
      );
      _rides.insert(0, importedRide);
      _persist();
      notifyListeners();
      unawaited(refreshHomeAiReport(force: true));
      return null;
    } on FITImportException catch (error) {
      return error.message;
    } catch (_) {
      return '所选文件不是可解析的 FIT 训练文件。';
    }
  }

  Future<void> _persist() async {
    await _preferences.setString(
      _profileStorageKey,
      jsonEncode(_profile.toJson()),
    );
    await _preferences.setString(
      _ridesStorageKey,
      jsonEncode(_rides.map((ride) => ride.toJson()).toList()),
    );
    if (_homeAiReport == null) {
      await _preferences.remove(_homeAiReportStorageKey);
    } else {
      await _preferences.setString(
        _homeAiReportStorageKey,
        jsonEncode(_homeAiReport!.toJson()),
      );
    }
    notifyListeners();
  }

  Future<void> refreshHomeAiReport({bool force = false}) async {
    if (_isRefreshingHomeAiReport) {
      return;
    }

    final ridesForReport = _rides.take(math.min(3, _rides.length)).toList();
    if (ridesForReport.isEmpty) {
      _homeAiReport = null;
      _homeAiReportError = null;
      await _persist();
      notifyListeners();
      return;
    }

    final rideIds = ridesForReport.map((ride) => ride.id).toList();
    if (!force &&
        _homeAiReport != null &&
        _homeAiReport!.version == Section11Protocol.recentRidesReportVersion &&
        _sameIntList(_homeAiReport!.rideIds, rideIds)) {
      return;
    }

    if (_profile.llmSettings.apiKey.trim().isEmpty) {
      _homeAiReport = null;
      _homeAiReportError = '请先在设置中填写 LLM 配置，之后导入新训练会自动更新首页 AI 报告。';
      await _persist();
      notifyListeners();
      return;
    }

    _isRefreshingHomeAiReport = true;
    _homeAiReport = null;
    _homeAiReportError = null;
    notifyListeners();

    try {
      final reportText = await Section11CoachService.analyzeRecentRides(
        settings: _profile.llmSettings,
        profile: _profile,
        rides: ridesForReport,
      );
      final sortedByTime = List<RideAnalysis>.from(ridesForReport)
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
      _homeAiReport = HomeAiReport(
        text: reportText,
        generatedAt: DateTime.now(),
        fromTime: sortedByTime.first.startTime,
        toTime: sortedByTime.last.startTime,
        rideIds: rideIds,
        version: Section11Protocol.recentRidesReportVersion,
      );
      _homeAiReportError = null;
      await _persist();
    } catch (error) {
      _homeAiReport = null;
      _homeAiReportError = error.toString();
      await _persist();
    } finally {
      _isRefreshingHomeAiReport = false;
      notifyListeners();
    }
  }

  bool _shouldRefreshHomeAiReport() {
    if (_rides.isEmpty || _profile.llmSettings.apiKey.trim().isEmpty) {
      return false;
    }
    final currentRideIds = _rides
        .take(math.min(3, _rides.length))
        .map((ride) => ride.id)
        .toList();
    if (_homeAiReport == null) {
      return true;
    }
    if (_homeAiReport!.version != Section11Protocol.recentRidesReportVersion) {
      return true;
    }
    return !_sameIntList(_homeAiReport!.rideIds, currentRideIds);
  }

  bool _sameIntList(List<int> left, List<int> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index += 1) {
      if (left[index] != right[index]) {
        return false;
      }
    }
    return true;
  }
}

class RootTabScreen extends StatefulWidget {
  const RootTabScreen({super.key});

  @override
  State<RootTabScreen> createState() => _RootTabScreenState();
}

class _RootTabScreenState extends State<RootTabScreen> {
  int currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    final pages = const [
      HomeScreen(),
      RideHistoryScreen(),
      SettingsScreen(),
    ];

    return Scaffold(
      body: IndexedStack(index: currentIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: currentIndex,
        onDestinationSelected: (index) {
          setState(() {
            currentIndex = index;
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: '首页',
          ),
          NavigationDestination(
            icon: Icon(Icons.directions_bike_outlined),
            selectedIcon: Icon(Icons.directions_bike),
            label: '记录',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: '设置',
          ),
        ],
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStoreScope.of(context);

    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final dashboard = store.dashboard;
        final profile = store.profile;

        return Scaffold(
          appBar: AppBar(
            title: const Text(
              '骑行助手',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '今天也骑得聪明一点',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primaryInk,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '先把训练记录、详情入口和身体数据配置跑通，后面再接真实数据和智能分析。',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      PillChip(label: 'FTP ${profile.ftp}W'),
                      PillChip(label: '${formatDecimal(profile.weightKilograms)}kg'),
                      PillChip(label: '${profile.ftpPerKilogram.toStringAsFixed(2)} W/kg'),
                    ],
                  ),
                  const SizedBox(height: 24),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              '本周骑行目标',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primaryInk,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              dashboard.weeklyProgress.progressText,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                color: AppColors.accentOrange,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: dashboard.weeklyProgress.ratio,
                            minHeight: 10,
                            backgroundColor: const Color(0xFFF1F5F9),
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              AppColors.accentOrange,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: StatTile(
                                title: '本周完成',
                                value:
                                    '${dashboard.weeklyProgress.currentKilometers.floor()} km',
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: StatTile(
                                title: '剩余',
                                value:
                                    '${math.max((dashboard.weeklyProgress.goalKilometers - dashboard.weeklyProgress.currentKilometers).floor(), 0)} km',
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      const Expanded(
                        child: SectionTitle(title: 'AI 分析报告'),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const RideHistoryScreen(),
                            ),
                          );
                        },
                        child: const Text(
                          '查看记录',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  HomeAiReportPanel(
                    report: store.homeAiReport,
                    isLoading: store.isRefreshingHomeAiReport,
                    errorMessage: store.homeAiReportError,
                    recentRides: dashboard.recentRides,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class RideHistoryScreen extends StatelessWidget {
  const RideHistoryScreen({super.key});

  Future<void> _handleImport(BuildContext context, AppStore store) async {
    final message = await store.importRideFromPicker();
    if (!context.mounted) {
      return;
    }

    if (message == null) {
      if (store.rides.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已导入训练：${store.rides.first.title}，首页 AI 报告更新中'),
          ),
        );
      }
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStoreScope.of(context);

    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text(
              '骑行记录',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            actions: [
              TextButton(
                onPressed: () => _handleImport(context, store),
                child: const Text('导入 FIT'),
              ),
            ],
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '最近训练记录',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primaryInk,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '当前先用本地模拟数据跑通训练流程，后面可以直接替换成你的真实骑行记录。',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(height: 18),
                  ...store.rides.map(
                    (ride) => Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: GestureDetector(
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => RideDetailScreen(rideId: ride.id),
                            ),
                          );
                        },
                        child: HistoryRideCard(ride: ride),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class RideDetailScreen extends StatelessWidget {
  const RideDetailScreen({super.key, required this.rideId});

  final int rideId;

  @override
  Widget build(BuildContext context) {
    final store = AppStoreScope.of(context);

    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final ride = store.rideById(rideId);

        return Scaffold(
          appBar: AppBar(
            title: const Text(
              '训练详情',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            actions: [
              TextButton(
                onPressed: () => _showEditTitleSheet(context, store, ride),
                child: const Text('改标题'),
              ),
            ],
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                ride.title,
                                style: const TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w900,
                                  color: AppColors.primaryInk,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.primaryInk,
                                side: const BorderSide(color: AppColors.cardBorder),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => RideAiAnalysisScreen(
                                      rideId: ride.id,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(
                                Icons.auto_awesome_outlined,
                                size: 18,
                              ),
                              label: const Text(
                                'AI 分析',
                                style: TextStyle(fontWeight: FontWeight.w800),
                              ),
                            ),
                        ],
                        ),
                        const SizedBox(height: 8),
                        if (ride.userTitle != null)
                          const Text(
                            '已使用自定义标题',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accentOrange,
                            ),
                          )
                        else if (ride.sourceTitle == null)
                          Text(
                            '当前为系统自动生成标题',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        const SizedBox(height: 8),
                        Text(
                          formatDateTime(ride.startTime),
                          style: TextStyle(color: Colors.grey.shade700),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: HeroMetric(
                                title: '距离',
                                value: ride.summary.distanceText,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: HeroMetric(
                                title: '时长',
                                value: ride.summary.durationText,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: HeroMetric(
                                title: '均速',
                                value: ride.summary.averageSpeedText,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  const SectionTitle(title: '训练概览'),
                  const SizedBox(height: 14),
                  GridView.count(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    childAspectRatio: 1.45,
                    children: [
                      DetailMetricCard(
                        title: '平均功率',
                        value: ride.summary.averagePowerText,
                        icon: Icons.bolt,
                      ),
                      DetailMetricCard(
                        title: '平均心率',
                        value: ride.summary.averageHeartRateText,
                        icon: Icons.favorite,
                      ),
                      DetailMetricCard(
                        title: '平均踏频',
                        value: '${ride.averageCadence} rpm',
                        icon: Icons.sync,
                      ),
                      DetailMetricCard(
                        title: '爬升',
                        value: '${ride.totalAscent} 米',
                        icon: Icons.terrain,
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      const Expanded(child: SectionTitle(title: '圈数预览')),
                      Text(
                        '${ride.laps.length} 圈',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppColors.accentOrange,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  AppCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: ride.laps.take(3).map((lap) {
                        final previewLaps = ride.laps.take(3).toList();
                        final isLast = lap.id == previewLaps.last.id;
                        return Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 14,
                              ),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 30,
                                    child: Text(
                                      '#${lap.id}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    lap.distanceLabel,
                                    style: TextStyle(color: Colors.grey.shade700),
                                  ),
                                  const Spacer(),
                                  Text(
                                    lap.durationLabel,
                                    style: TextStyle(color: Colors.grey.shade700),
                                  ),
                                  const Spacer(),
                                  Text(
                                    '${lap.speedLabel} km/h',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.primaryInk,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!isLast)
                              const Divider(height: 1, indent: 16, endIndent: 16),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 24),
                  const SectionTitle(title: '训练备注'),
                  const SizedBox(height: 14),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ride.insight.highlight,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: AppColors.accentOrange,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          ride.insight.message,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accentOrange,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(58),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AnalysisShareScreen(rideId: ride.id),
                        ),
                      );
                    },
                    child: const Row(
                      children: [
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '进入分析页',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              SizedBox(height: 4),
                              Text(
                                '查看完整指标、海拔曲线和分析卡片布局',
                                style: TextStyle(fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.arrow_circle_right_outlined),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showEditTitleSheet(
    BuildContext context,
    AppStore store,
    RideAnalysis ride,
  ) async {
    final controller = TextEditingController(
      text: ride.userTitle ?? ride.sourceTitle ?? '',
    );

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.of(context).viewInsets.bottom + 20,
          ),
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              final normalized = value.text.trim();
              final hasSourceTitle =
                  ride.sourceTitle != null && ride.sourceTitle!.trim().isNotEmpty;
              final previewTitle = normalized.isNotEmpty
                  ? normalized
                  : hasSourceTitle
                      ? ride.sourceTitle!.trim()
                      : ride.generatedTitle;

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '编辑标题',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primaryInk,
                    ),
                  ),
                  const SizedBox(height: 18),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: '输入自定义标题',
                      filled: true,
                      fillColor: AppColors.pageBackground,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '留空后会优先使用原始标题；如果原始标题也没有，就自动生成中文标题。',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 20),
                  PreviewRow(title: '当前显示', value: previewTitle),
                  const SizedBox(height: 10),
                  PreviewRow(title: '自动生成', value: ride.generatedTitle),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('取消'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.accentOrange,
                          ),
                          onPressed: () {
                            store.updateRideTitle(ride.id, controller.text);
                            Navigator.of(context).pop();
                          },
                          child: const Text('保存'),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );

    controller.dispose();
  }
}

class AnalysisShareScreen extends StatefulWidget {
  const AnalysisShareScreen({super.key, required this.rideId});

  final int rideId;

  @override
  State<AnalysisShareScreen> createState() => _AnalysisShareScreenState();
}

class _AnalysisShareScreenState extends State<AnalysisShareScreen> {
  bool showAllMetrics = false;

  @override
  Widget build(BuildContext context) {
    final store = AppStoreScope.of(context);

    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final ride = store.rideById(widget.rideId);
        final visibleMetrics =
            showAllMetrics ? ride.metrics : ride.metrics.take(4).toList();

        return Scaffold(
          appBar: AppBar(),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      IconButton.filledTonal(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.chevron_left),
                        color: AppColors.primaryInk,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white,
                          fixedSize: const Size(48, 48),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              ride.title,
                              style: const TextStyle(
                                fontSize: 30,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primaryInk,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '${formatDateTime(ride.startTime)} • ${ride.headerDistanceKilometers} 公里骑行',
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  GridView.count(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    childAspectRatio: 1.35,
                    children: visibleMetrics
                        .map((metric) => AnalysisMetricCard(metric: metric))
                        .toList(),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        setState(() {
                          showAllMetrics = !showAllMetrics;
                        });
                      },
                      icon: Icon(
                        showAllMetrics
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                      ),
                      label: Text(showAllMetrics ? '收起指标' : '展开全部指标'),
                    ),
                  ),
                  const SizedBox(height: 24),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.terrain, color: AppColors.accentOrange),
                            SizedBox(width: 8),
                            Text(
                              '海拔曲线（米）',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primaryInk,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 220,
                          child: CustomPaint(
                            painter: ElevationChartPainter(
                              samples: ride.elevationSamples,
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(28),
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.cardBorder),
                        color: Colors.white,
                      ),
                      child: Column(
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(20),
                            color: AppColors.primaryInk,
                            child: const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '分圈',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                SizedBox(height: 6),
                                Text(
                                  '本次训练的分圈概览',
                                  style: TextStyle(
                                    color: Color(0xB3FFFFFF),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ...ride.laps.expand((lap) {
                            final widgets = <Widget>[
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 34,
                                      child: Text(
                                        '#${lap.id}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    Expanded(child: Text(lap.distanceLabel)),
                                    Expanded(child: Text(lap.durationLabel)),
                                    Expanded(
                                      child: Text(
                                        '${lap.speedLabel} km/h',
                                        textAlign: TextAlign.end,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.primaryInk,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ];

                            if (lap.id != ride.laps.last.id) {
                              widgets.add(
                                const Divider(height: 1, indent: 16, endIndent: 16),
                              );
                            }
                            return widgets;
                          }),
                          Container(
                            width: double.infinity,
                            color: const Color(0xFFF1F5F9),
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              '总圈数：${ride.laps.length}',
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      gradient: const LinearGradient(
                        colors: [
                          AppColors.accentOrange,
                          Color(0xFFF97316),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ride.insight.title,
                          style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          ride.insight.message,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xE6FFFFFF),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.trending_up,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              ride.insight.highlight,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class RideAiAnalysisScreen extends StatefulWidget {
  const RideAiAnalysisScreen({super.key, required this.rideId});

  final int rideId;

  @override
  State<RideAiAnalysisScreen> createState() => _RideAiAnalysisScreenState();
}

class _RideAiAnalysisScreenState extends State<RideAiAnalysisScreen> {
  Future<String>? _analysisFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _analysisFuture ??= _loadAnalysis();
  }

  Future<String> _loadAnalysis() async {
    final store = AppStoreScope.of(context);
    final ride = store.rideById(widget.rideId);
    final recentRides = store.rides
        .where((item) => item.id != ride.id)
        .take(4)
        .toList();

    return Section11CoachService.analyzeRide(
      settings: store.profile.llmSettings,
      profile: store.profile,
      ride: ride,
      recentRides: recentRides,
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppStoreScope.of(context).profile.llmSettings;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'AI 分析',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: SafeArea(
        child: FutureBuilder<String>(
          future: _analysisFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 18),
                      Text(
                        '正在按 Section 11 风格分析本次训练...',
                        style: TextStyle(
                          fontSize: 16,
                          color: Colors.grey.shade800,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${settings.provider.label} · ${settings.model}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            if (snapshot.hasError) {
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                children: [
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.error_outline, color: AppColors.accentOrange),
                            SizedBox(width: 8),
                            Text(
                              '分析失败',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primaryInk,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          snapshot.error.toString(),
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.accentOrange,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () {
                            setState(() {
                              _analysisFuture = _loadAnalysis();
                            });
                          },
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }

            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              children: [
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          MiniPill(text: settings.provider.label),
                          MiniPill(text: settings.model),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                AiAnalysisReport(text: snapshot.data ?? ''),
              ],
            );
          },
        ),
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final ageController = TextEditingController();
  final heightController = TextEditingController();
  final weightController = TextEditingController();
  final ftpController = TextEditingController();
  final maxHeartRateController = TextEditingController();
  final restingHeartRateController = TextEditingController();
  final weeklyGoalController = TextEditingController();
  final llmModelController = TextEditingController();
  final llmApiKeyController = TextEditingController();
  final llmBaseUrlController = TextEditingController();

  bool initialized = false;
  bool isTestingLlm = false;
  bool isLlmApiKeyObscured = true;
  LlmProvider llmProvider = LlmProvider.openai;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      final profile = AppStoreScope.of(context).profile;
      _syncControllers(profile);
      initialized = true;
    }
  }

  @override
  void dispose() {
    ageController.dispose();
    heightController.dispose();
    weightController.dispose();
    ftpController.dispose();
    maxHeartRateController.dispose();
    restingHeartRateController.dispose();
    weeklyGoalController.dispose();
    llmModelController.dispose();
    llmApiKeyController.dispose();
    llmBaseUrlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStoreScope.of(context);

    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final profile = store.profile;

        return Scaffold(
          appBar: AppBar(
            title: const Text(
              '设置',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
            actions: [
              TextButton(
                onPressed: () => _saveProfile(context, store),
                child: const Text('保存'),
              ),
            ],
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              children: [
                const SettingsSectionTitle(title: '身体数据'),
                AppCard(
                  child: Column(
                    children: [
                      NumericInputRow(
                        title: '年龄',
                        unit: '岁',
                        controller: ageController,
                        keyboardType: TextInputType.number,
                      ),
                      const Divider(height: 24),
                      NumericInputRow(
                        title: '身高',
                        unit: 'cm',
                        controller: heightController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                      const Divider(height: 24),
                      NumericInputRow(
                        title: '体重',
                        unit: 'kg',
                        controller: weightController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                const SettingsSectionTitle(title: '骑行能力'),
                AppCard(
                  child: Column(
                    children: [
                      NumericInputRow(
                        title: 'FTP',
                        unit: 'W',
                        controller: ftpController,
                        keyboardType: TextInputType.number,
                      ),
                      const Divider(height: 24),
                      NumericInputRow(
                        title: '最大心率',
                        unit: 'bpm',
                        controller: maxHeartRateController,
                        keyboardType: TextInputType.number,
                      ),
                      const Divider(height: 24),
                      NumericInputRow(
                        title: '静息心率',
                        unit: 'bpm',
                        controller: restingHeartRateController,
                        keyboardType: TextInputType.number,
                      ),
                      const Divider(height: 24),
                      NumericInputRow(
                        title: '周训练目标',
                        unit: 'km',
                        controller: weeklyGoalController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ],
                  ),
                ),
                const SettingsSectionTitle(title: '当前状态'),
                AppCard(
                  child: Column(
                    children: [
                      SettingsStatRow(
                        title: 'FTP/kg',
                        value: profile.ftpPerKilogram.toStringAsFixed(2),
                      ),
                      const Divider(height: 24),
                      SettingsStatRow(
                        title: 'BMI',
                        value: profile.bodyMassIndex.toStringAsFixed(1),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                const SettingsSectionTitle(title: 'LLM 设置'),
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DropdownButtonFormField<LlmProvider>(
                        initialValue: llmProvider,
                        decoration: const InputDecoration(
                          labelText: '厂商',
                          border: InputBorder.none,
                          isDense: true,
                        ),
                        items: LlmProvider.values
                            .map(
                              (provider) => DropdownMenuItem(
                                value: provider,
                                child: Text(provider.label),
                              ),
                            )
                            .toList(),
                        onChanged: (value) {
                          if (value == null) {
                            return;
                          }
                          setState(() {
                            final previousDefault = llmProvider.defaultModel;
                            llmProvider = value;
                            if (llmModelController.text.trim().isEmpty ||
                                llmModelController.text.trim() ==
                                    previousDefault) {
                              llmModelController.text = value.defaultModel;
                            }
                            if (llmBaseUrlController.text.trim().isEmpty) {
                              llmBaseUrlController.text =
                                  value.defaultBaseUrl;
                            }
                          });
                        },
                      ),
                      const Divider(height: 24),
                      TextField(
                        controller: llmModelController,
                        enableInteractiveSelection: true,
                        decoration: InputDecoration(
                          labelText: '模型',
                          hintText: llmProvider.defaultModel,
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ),
                      const Divider(height: 24),
                      TextField(
                        controller: llmApiKeyController,
                        obscureText: isLlmApiKeyObscured,
                        enableInteractiveSelection: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        decoration: InputDecoration(
                          labelText: 'API Key',
                          hintText: '输入 API Key',
                          border: InputBorder.none,
                          isDense: true,
                          suffixIcon: IconButton(
                            onPressed: () {
                              setState(() {
                                isLlmApiKeyObscured = !isLlmApiKeyObscured;
                              });
                            },
                            icon: Icon(
                              isLlmApiKeyObscured
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            tooltip: isLlmApiKeyObscured ? '显示' : '隐藏',
                          ),
                        ),
                      ),
                      const Divider(height: 24),
                      TextField(
                        controller: llmBaseUrlController,
                        enableInteractiveSelection: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(
                          labelText: 'Base URL',
                          hintText: llmProvider.defaultBaseUrl,
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        llmProvider == LlmProvider.litellm
                            ? 'LiteLLM 建议填写代理地址，例如 https://your-proxy.example.com'
                            : 'Base URL 可直接手填，默认会先带出对应厂商的常用地址。',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.primaryInk,
                        ),
                        onPressed: isTestingLlm
                            ? null
                            : () => _testLlmConnection(context),
                        icon: isTestingLlm
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.wifi_tethering_outlined),
                        label: Text(isTestingLlm ? '测试中...' : '测试连接'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accentOrange,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(54),
                  ),
                  onPressed: () => _saveProfile(context, store),
                  child: const Text('保存'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _syncControllers(UserProfile profile) {
    ageController.text = '${profile.age}';
    heightController.text = formatDecimal(profile.heightCentimeters);
    weightController.text = formatDecimal(profile.weightKilograms);
    ftpController.text = '${profile.ftp}';
    maxHeartRateController.text = '${profile.maxHeartRate}';
    restingHeartRateController.text = '${profile.restingHeartRate}';
    weeklyGoalController.text =
        formatDecimal(profile.weeklyTrainingGoalKilometers);
    llmProvider = profile.llmSettings.provider;
    llmModelController.text = profile.llmSettings.model;
    llmApiKeyController.text = profile.llmSettings.apiKey;
    llmBaseUrlController.text = profile.llmSettings.baseUrl;
  }

  void _saveProfile(BuildContext context, AppStore store) {
    final current = store.profile;
    final updated = current.copyWith(
      age: clampInt(ageController.text, 10, 90) ?? current.age,
      heightCentimeters:
          clampDouble(heightController.text, 120, 220, 1) ??
              current.heightCentimeters,
      weightKilograms:
          clampDouble(weightController.text, 35, 150, 1) ??
              current.weightKilograms,
      ftp: clampInt(ftpController.text, 80, 450) ?? current.ftp,
      maxHeartRate:
          clampInt(maxHeartRateController.text, 120, 220) ??
              current.maxHeartRate,
      restingHeartRate:
          clampInt(restingHeartRateController.text, 35, 90) ??
              current.restingHeartRate,
      weeklyTrainingGoalKilometers:
          clampDouble(weeklyGoalController.text, 50, 500, 1) ??
              current.weeklyTrainingGoalKilometers,
      llmSettings: current.llmSettings.copyWith(
        provider: llmProvider,
        model: llmModelController.text.trim().isEmpty
            ? llmProvider.defaultModel
            : llmModelController.text.trim(),
        apiKey: llmApiKeyController.text.trim(),
        baseUrl: llmBaseUrlController.text.trim().isEmpty
            ? llmProvider.defaultBaseUrl
            : llmBaseUrlController.text.trim(),
      ),
    );

    store.updateProfile(updated);
    _syncControllers(updated);
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已更新设置')),
    );
  }

  Future<void> _testLlmConnection(BuildContext context) async {
    final settings = LlmSettings(
      provider: llmProvider,
      model: llmModelController.text.trim().isEmpty
          ? llmProvider.defaultModel
          : llmModelController.text.trim(),
      apiKey: llmApiKeyController.text.trim(),
      baseUrl: llmBaseUrlController.text.trim().isEmpty
          ? llmProvider.defaultBaseUrl
          : llmBaseUrlController.text.trim(),
    );

    setState(() {
      isTestingLlm = true;
    });

    try {
      final response = await Section11CoachService.testConnection(
        settings: settings,
      );
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('连接成功：$response')),
      );
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('连接失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() {
          isTestingLlm = false;
        });
      }
    }
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w900,
        color: AppColors.primaryInk,
      ),
    );
  }
}

class SettingsSectionTitle extends StatelessWidget {
  const SettingsSectionTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w900,
          color: AppColors.primaryInk,
        ),
      ),
    );
  }
}

class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: AppColors.cardBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 16,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

class AiAnalysisReport extends StatelessWidget {
  const AiAnalysisReport({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final sections = parseAiAnalysisSections(text);
    if (sections.isEmpty) {
      return AppCard(
        child: SelectableText.rich(
          buildInlineMarkdownSpan(
            text.trim(),
            const TextStyle(
              fontSize: 15,
              height: 1.7,
              color: AppColors.primaryInk,
            ),
          ),
        ),
      );
    }

    return Column(
      children: sections.asMap().entries.map((entry) {
        final index = entry.key;
        final section = entry.value;
        return Padding(
          padding: EdgeInsets.only(bottom: index == sections.length - 1 ? 0 : 16),
          child: _AiAnalysisSectionCard(
            section: section,
            highlighted: index == 0,
          ),
        );
      }).toList(),
    );
  }
}

class HomeAiReportPanel extends StatelessWidget {
  const HomeAiReportPanel({
    super.key,
    required this.report,
    required this.isLoading,
    required this.errorMessage,
    required this.recentRides,
  });

  final HomeAiReport? report;
  final bool isLoading;
  final String? errorMessage;
  final List<RideAnalysis> recentRides;

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
                SizedBox(width: 10),
                Text(
                  '正在更新首页 AI 报告',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppColors.primaryInk,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '会分析最近 ${recentRides.length} 次训练，并带上每次训练的时间参数。',
              style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
            ),
          ],
        ),
      );
    }

    if (report == null) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '首页 AI 报告暂不可用',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: AppColors.primaryInk,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              errorMessage ?? '导入新训练后会自动分析最近三次训练。',
              style: TextStyle(fontSize: 14, height: 1.7, color: Colors.grey.shade700),
            ),
          ],
        ),
      );
    }

    final readyReport = report!;
    final sections = parseAiAnalysisSections(readyReport.text);
    final summaryText = sections.isNotEmpty
        ? [
            ...sections.first.paragraphs,
            if (sections.first.bullets.isNotEmpty) sections.first.bullets.first,
          ].where((item) => item.trim().isNotEmpty).join('\n').trim()
        : readyReport.text.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4ED),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '最近三次训练综合判断',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: AppColors.primaryInk,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SelectableText.rich(
                      buildInlineMarkdownSpan(
                        summaryText,
                        const TextStyle(
                          fontSize: 15,
                          height: 1.7,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryInk,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  MiniPill(text: '${readyReport.rideIds.length} 次训练'),
                  MiniPill(
                    text:
                        '${formatDateTime(readyReport.fromTime)} -> ${formatDateTime(readyReport.toTime)}',
                  ),
                  MiniPill(
                    text: '更新于 ${formatDateTime(readyReport.generatedAt)}',
                  ),
                ],
              ),
              if (recentRides.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  '样本训练趋势',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primaryInk,
                  ),
                ),
                const SizedBox(height: 10),
                _HomeAiTrendChart(rides: recentRides),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        AiAnalysisReport(text: readyReport.text),
      ],
    );
  }
}

class _HomeAiTrendChart extends StatelessWidget {
  const _HomeAiTrendChart({required this.rides});

  final List<RideAnalysis> rides;

  @override
  Widget build(BuildContext context) {
    final sortedRides = List<RideAnalysis>.from(rides)
      ..sort((a, b) => a.startTime.compareTo(b.startTime));

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.pageBackground,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '平均功率折线',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primaryInk,
                  ),
                ),
              ),
              Text(
                '${sortedRides.last.averagePower} W',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.accentOrange,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '按时间展示最近三次训练的平均功率变化',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 160,
            child: CustomPaint(
              painter: HomeAiTrendChartPainter(rides: sortedRides),
              child: const SizedBox.expand(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: sortedRides
                .map(
                  (ride) => MiniPill(
                    text:
                        '${pad(ride.startTime.month)}-${pad(ride.startTime.day)} ${ride.averagePower}W / ${ride.averageHeartRate}bpm',
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }
}

class HomeAiTrendChartPainter extends CustomPainter {
  HomeAiTrendChartPainter({required this.rides});

  final List<RideAnalysis> rides;

  @override
  void paint(Canvas canvas, Size size) {
    if (rides.isEmpty) {
      return;
    }

    const leftPadding = 20.0;
    const rightPadding = 12.0;
    const topPadding = 14.0;
    const bottomPadding = 28.0;
    final chartWidth = size.width - leftPadding - rightPadding;
    final chartHeight = size.height - topPadding - bottomPadding;

    final powers = rides.map((ride) => ride.averagePower.toDouble()).toList();
    final minPower = powers.reduce(math.min);
    final maxPower = powers.reduce(math.max);
    final paddedMin = math.max(minPower - 15, 0);
    final paddedMax = maxPower + 15;
    final range = math.max(paddedMax - paddedMin, 1);

    final gridPaint = Paint()
      ..color = const Color(0xFFDCE4EE)
      ..strokeWidth = 1;
    for (var i = 0; i < 3; i += 1) {
      final y = topPadding + chartHeight * i / 2;
      canvas.drawLine(
        Offset(leftPadding, y),
        Offset(size.width - rightPadding, y),
        gridPaint,
      );
    }

    final points = <Offset>[];
    for (var i = 0; i < rides.length; i += 1) {
      final ratioX = rides.length == 1 ? 0.5 : i / (rides.length - 1);
      final x = leftPadding + chartWidth * ratioX;
      final y = topPadding +
          chartHeight * (1 - ((rides[i].averagePower - paddedMin) / range));
      points.add(Offset(x, y));
    }

    final path = Path();
    for (var i = 0; i < points.length; i += 1) {
      if (i == 0) {
        path.moveTo(points[i].dx, points[i].dy);
      } else {
        path.lineTo(points[i].dx, points[i].dy);
      }
    }

    final areaPath = Path.from(path)
      ..lineTo(points.last.dx, topPadding + chartHeight)
      ..lineTo(points.first.dx, topPadding + chartHeight)
      ..close();

    final areaPaint = Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0x44EA580C),
          Color(0x08EA580C),
        ],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      ).createShader(
        Rect.fromLTWH(leftPadding, topPadding, chartWidth, chartHeight),
      );
    canvas.drawPath(areaPath, areaPaint);

    final linePaint = Paint()
      ..color = AppColors.accentOrange
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, linePaint);

    final pointPaint = Paint()..color = AppColors.accentOrange;
    final pointBorderPaint = Paint()..color = Colors.white;
    final labelStyle = const TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      color: AppColors.primaryInk,
    );
    final axisStyle = TextStyle(
      fontSize: 11,
      color: Colors.grey.shade700,
    );

    for (var i = 0; i < points.length; i += 1) {
      canvas.drawCircle(points[i], 5.5, pointBorderPaint);
      canvas.drawCircle(points[i], 4, pointPaint);

      final valuePainter = TextPainter(
        text: TextSpan(text: '${rides[i].averagePower}W', style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      valuePainter.paint(
        canvas,
        Offset(
          points[i].dx - valuePainter.width / 2,
          math.max(points[i].dy - 24, 0),
        ),
      );

      final dateText = '${pad(rides[i].startTime.month)}-${pad(rides[i].startTime.day)}';
      final datePainter = TextPainter(
        text: TextSpan(text: dateText, style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      datePainter.paint(
        canvas,
        Offset(
          points[i].dx - datePainter.width / 2,
          size.height - bottomPadding + 8,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant HomeAiTrendChartPainter oldDelegate) {
    return oldDelegate.rides != rides;
  }
}

class _AiAnalysisSectionCard extends StatelessWidget {
  const _AiAnalysisSectionCard({
    required this.section,
    required this.highlighted,
  });

  final AiAnalysisSectionData section;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final accentColor = highlighted
        ? AppColors.accentOrange
        : AppColors.primaryInk;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 6,
                height: 24,
                decoration: BoxDecoration(
                  color: accentColor,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  section.title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    color: AppColors.primaryInk,
                  ),
                ),
              ),
            ],
          ),
          if (section.paragraphs.isNotEmpty) const SizedBox(height: 16),
          ...section.paragraphs.map(
            (paragraph) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SelectableText.rich(
                buildInlineMarkdownSpan(
                  paragraph,
                  TextStyle(
                    fontSize: highlighted ? 16 : 15,
                    height: 1.75,
                    fontWeight: highlighted ? FontWeight.w600 : FontWeight.w500,
                    color: AppColors.primaryInk,
                  ),
                ),
              ),
            ),
          ),
          ...section.bullets.map(
            (bullet) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: accentColor,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText.rich(
                      buildInlineMarkdownSpan(
                        bullet,
                        const TextStyle(
                          fontSize: 15,
                          height: 1.7,
                          color: AppColors.primaryInk,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AiAnalysisSectionData {
  const AiAnalysisSectionData({
    required this.title,
    required this.paragraphs,
    required this.bullets,
  });

  final String title;
  final List<String> paragraphs;
  final List<String> bullets;
}

TextSpan buildInlineMarkdownSpan(String text, TextStyle baseStyle) {
  final matches = RegExp(r'\*\*(.+?)\*\*').allMatches(text);
  if (matches.isEmpty) {
    return TextSpan(text: text, style: baseStyle);
  }

  final children = <InlineSpan>[];
  var cursor = 0;
  for (final match in matches) {
    if (match.start > cursor) {
      children.add(
        TextSpan(
          text: text.substring(cursor, match.start),
          style: baseStyle,
        ),
      );
    }

    final boldText = match.group(1);
    if (boldText != null && boldText.isNotEmpty) {
      children.add(
        TextSpan(
          text: boldText,
          style: baseStyle.copyWith(fontWeight: FontWeight.w800),
        ),
      );
    }
    cursor = match.end;
  }

  if (cursor < text.length) {
    children.add(
      TextSpan(
        text: text.substring(cursor),
        style: baseStyle,
      ),
    );
  }

  return TextSpan(style: baseStyle, children: children);
}

List<AiAnalysisSectionData> parseAiAnalysisSections(String text) {
  final normalized = text.replaceAll('\r\n', '\n').trim();
  if (normalized.isEmpty) {
    return const [];
  }

  final lines = normalized.split('\n');
  final sections = <AiAnalysisSectionData>[];
  String currentTitle = '分析结果';
  final paragraphBuffer = <String>[];
  final paragraphs = <String>[];
  final bullets = <String>[];
  var hasExplicitSection = false;

  void flushParagraph() {
    if (paragraphBuffer.isEmpty) {
      return;
    }
    paragraphs.add(paragraphBuffer.join('\n').trim());
    paragraphBuffer.clear();
  }

  void flushSection() {
    flushParagraph();
    if (paragraphs.isEmpty && bullets.isEmpty) {
      return;
    }
    sections.add(
      AiAnalysisSectionData(
        title: currentTitle,
        paragraphs: List<String>.from(paragraphs),
        bullets: List<String>.from(bullets),
      ),
    );
    paragraphs.clear();
    bullets.clear();
  }

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      flushParagraph();
      continue;
    }

    if (line.startsWith('## ')) {
      hasExplicitSection = true;
      flushSection();
      currentTitle = line.substring(3).trim();
      continue;
    }

    final bulletMatch = RegExp(r'^([-*•]|\d+\.)\s+(.+)$').firstMatch(line);
    if (bulletMatch != null) {
      flushParagraph();
      bullets.add(bulletMatch.group(2)!.trim());
      continue;
    }

    paragraphBuffer.add(line);
  }

  flushSection();

  if (sections.isNotEmpty || hasExplicitSection) {
    return sections;
  }

  return [
    AiAnalysisSectionData(
      title: '分析结果',
      paragraphs: [normalized],
      bullets: const [],
    ),
  ];
}

class PillChip extends StatelessWidget {
  const PillChip({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.primaryInk,
        ),
      ),
    );
  }
}

class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.pageBackground,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.primaryInk,
            ),
          ),
        ],
      ),
    );
  }
}

class LatestRideCard extends StatelessWidget {
  const LatestRideCard({super.key, required this.ride});

  final RideAnalysis ride;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.primaryInk, Color(0xF2192A49)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1F000000),
            blurRadius: 18,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ride.title,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      formatDateTime(ride.startTime),
                      style: const TextStyle(color: Color(0xCCFFFFFF)),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.arrow_outward,
                color: Color(0xD9FFFFFF),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: HighlightMetric(
                  title: '距离',
                  value: ride.summary.distanceText,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: HighlightMetric(
                  title: '时长',
                  value: ride.summary.durationText,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: HighlightMetric(
                  title: '均功率',
                  value: ride.summary.averagePowerText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              ride.insight.highlight,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class HighlightMetric extends StatelessWidget {
  const HighlightMetric({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Color(0xB3FFFFFF),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          value,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
      ],
    );
  }
}

class RideListCard extends StatelessWidget {
  const RideListCard({super.key, required this.ride});

  final RideAnalysis ride;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ride.title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppColors.primaryInk,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  formatDateTime(ride.startTime),
                  style: TextStyle(color: Colors.grey.shade700),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    MiniPill(text: ride.summary.distanceText),
                    MiniPill(text: ride.summary.averageSpeedText),
                    MiniPill(text: ride.summary.averagePowerText),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Icon(Icons.chevron_right, color: Colors.black45),
          ),
        ],
      ),
    );
  }
}

class MiniPill extends StatelessWidget {
  const MiniPill({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.pageBackground,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.primaryInk,
        ),
      ),
    );
  }
}

class HistoryRideCard extends StatelessWidget {
  const HistoryRideCard({super.key, required this.ride});

  final RideAnalysis ride;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ride.title,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: AppColors.primaryInk,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      formatDateTime(ride.startTime),
                      style: TextStyle(color: Colors.grey.shade700),
                    ),
                  ],
                ),
              ),
              Text(
                ride.insight.highlight,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.accentOrange,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              MiniPill(text: ride.summary.distanceText),
              MiniPill(text: ride.summary.durationText),
              MiniPill(text: ride.summary.averagePowerText),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: HistoryMetric(
                  title: '均速',
                  value: ride.summary.averageSpeedText,
                ),
              ),
              Expanded(
                child: HistoryMetric(
                  title: '均心率',
                  value: ride.summary.averageHeartRateText,
                ),
              ),
              Expanded(
                child: HistoryMetric(
                  title: '爬升',
                  value: '${ride.totalAscent} 米',
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.black45),
            ],
          ),
        ],
      ),
    );
  }
}

class HistoryMetric extends StatelessWidget {
  const HistoryMetric({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: AppColors.primaryInk,
          ),
        ),
      ],
    );
  }
}

class HeroMetric extends StatelessWidget {
  const HeroMetric({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.pageBackground,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.primaryInk,
            ),
          ),
        ],
      ),
    );
  }
}

class DetailMetricCard extends StatelessWidget {
  const DetailMetricCard({
    super.key,
    required this.title,
    required this.value,
    required this.icon,
  });

  final String title;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: Colors.grey.shade600),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.grey.shade700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            value,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w900,
              color: AppColors.primaryInk,
            ),
          ),
        ],
      ),
    );
  }
}

class PreviewRow extends StatelessWidget {
  const PreviewRow({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(title),
        const Spacer(),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.primaryInk,
            ),
          ),
        ),
      ],
    );
  }
}

class AnalysisMetricCard extends StatelessWidget {
  const AnalysisMetricCard({super.key, required this.metric});

  final RideMetric metric;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            metric.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: 4,
            children: [
              Text(
                metric.value,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: AppColors.primaryInk,
                ),
              ),
              if (metric.unit.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    metric.unit,
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class NumericInputRow extends StatelessWidget {
  const NumericInputRow({
    super.key,
    required this.title,
    required this.unit,
    required this.controller,
    required this.keyboardType,
  });

  final String title;
  final String unit;
  final TextEditingController controller;
  final TextInputType keyboardType;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.primaryInk,
            ),
          ),
        ),
        SizedBox(
          width: 120,
          child: TextField(
            controller: controller,
            keyboardType: keyboardType,
            textAlign: TextAlign.end,
            decoration: const InputDecoration(
              isDense: true,
              hintText: '输入',
              border: InputBorder.none,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(unit, style: TextStyle(color: Colors.grey.shade700)),
      ],
    );
  }
}

class SettingsStatRow extends StatelessWidget {
  const SettingsStatRow({super.key, required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(title),
        const Spacer(),
        Text(
          value,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            color: AppColors.primaryInk,
          ),
        ),
      ],
    );
  }
}

class ElevationChartPainter extends CustomPainter {
  ElevationChartPainter({required this.samples});

  final List<ElevationSample> samples;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2) {
      return;
    }

    final minAltitude = samples
        .map((sample) => sample.altitudeMeters)
        .reduce(math.min);
    final maxAltitude = samples
        .map((sample) => sample.altitudeMeters)
        .reduce(math.max);
    final altitudeRange = math.max(maxAltitude - minAltitude, 1);
    final maxDistance = samples.last.distanceKilometers;

    final gridPaint = Paint()
      ..color = const Color(0xFFE2E8F0)
      ..strokeWidth = 1;

    for (var i = 0; i <= 4; i++) {
      final dy = size.height * i / 4;
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), gridPaint);
    }

    final path = Path();
    for (var i = 0; i < samples.length; i++) {
      final sample = samples[i];
      final x = maxDistance == 0
          ? 0.0
          : (sample.distanceKilometers / maxDistance) * size.width;
      final y = size.height -
          ((sample.altitudeMeters - minAltitude) / altitudeRange) * size.height;

      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final areaPath = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final areaPaint = Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0x66EA580C),
          Color(0x11EA580C),
        ],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      ).createShader(Offset.zero & size);

    final linePaint = Paint()
      ..color = AppColors.accentOrange
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(areaPath, areaPaint);
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant ElevationChartPainter oldDelegate) {
    return oldDelegate.samples != samples;
  }
}

class AppColors {
  static const primaryInk = Color(0xFF0E172A);
  static const accentOrange = Color(0xFFEA580C);
  static const cardBorder = Color(0xFFE2E8F0);
  static const pageBackground = Color(0xFFF1F5F9);
}

class UserProfile {
  const UserProfile({
    required this.age,
    required this.ftp,
    required this.maxHeartRate,
    required this.restingHeartRate,
    required this.weightKilograms,
    required this.heightCentimeters,
    required this.weeklyTrainingGoalKilometers,
    required this.llmSettings,
  });

  final int age;
  final int ftp;
  final int maxHeartRate;
  final int restingHeartRate;
  final double weightKilograms;
  final double heightCentimeters;
  final double weeklyTrainingGoalKilometers;
  final LlmSettings llmSettings;

  factory UserProfile.defaults() {
    return UserProfile(
      age: 23,
      ftp: 140,
      maxHeartRate: 190,
      restingHeartRate: 60,
      weightKilograms: 64,
      heightCentimeters: 172,
      weeklyTrainingGoalKilometers: 150,
      llmSettings: LlmSettings.defaults(),
    );
  }

  double get ftpPerKilogram {
    if (weightKilograms <= 0) {
      return 0;
    }
    return ftp / weightKilograms;
  }

  double get bodyMassIndex {
    if (heightCentimeters <= 0) {
      return 0;
    }
    final heightMeters = heightCentimeters / 100;
    return weightKilograms / (heightMeters * heightMeters);
  }

  UserProfile copyWith({
    int? age,
    int? ftp,
    int? maxHeartRate,
    int? restingHeartRate,
    double? weightKilograms,
    double? heightCentimeters,
    double? weeklyTrainingGoalKilometers,
    LlmSettings? llmSettings,
  }) {
    return UserProfile(
      age: age ?? this.age,
      ftp: ftp ?? this.ftp,
      maxHeartRate: maxHeartRate ?? this.maxHeartRate,
      restingHeartRate: restingHeartRate ?? this.restingHeartRate,
      weightKilograms: weightKilograms ?? this.weightKilograms,
      heightCentimeters: heightCentimeters ?? this.heightCentimeters,
      weeklyTrainingGoalKilometers:
          weeklyTrainingGoalKilometers ?? this.weeklyTrainingGoalKilometers,
      llmSettings: llmSettings ?? this.llmSettings,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'age': age,
      'ftp': ftp,
      'maxHeartRate': maxHeartRate,
      'restingHeartRate': restingHeartRate,
      'weightKilograms': weightKilograms,
      'heightCentimeters': heightCentimeters,
      'weeklyTrainingGoalKilometers': weeklyTrainingGoalKilometers,
      'llmSettings': llmSettings.toJson(),
    };
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      age: (json['age'] as num?)?.toInt() ?? 23,
      ftp: (json['ftp'] as num?)?.toInt() ?? 140,
      maxHeartRate: (json['maxHeartRate'] as num?)?.toInt() ?? 190,
      restingHeartRate: (json['restingHeartRate'] as num?)?.toInt() ?? 60,
      weightKilograms: (json['weightKilograms'] as num?)?.toDouble() ?? 64,
      heightCentimeters: (json['heightCentimeters'] as num?)?.toDouble() ?? 172,
      weeklyTrainingGoalKilometers:
          (json['weeklyTrainingGoalKilometers'] as num?)?.toDouble() ?? 150,
      llmSettings: LlmSettings.fromJson(
        (json['llmSettings'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }
}

class RideAnalysis {
  const RideAnalysis({
    required this.id,
    required this.sourceTitle,
    required this.userTitle,
    required this.startTime,
    required this.totalDistanceMeters,
    required this.totalTimerTime,
    required this.averageSpeedMetersPerSecond,
    required this.maxSpeedMetersPerSecond,
    required this.averagePower,
    required this.maxPower,
    required this.averageHeartRate,
    required this.maxHeartRate,
    required this.averageCadence,
    required this.totalCalories,
    required this.totalAscent,
    required this.totalDescent,
    required this.elevationSamples,
    required this.laps,
    required this.insight,
  });

  final int id;
  final String? sourceTitle;
  final String? userTitle;
  final DateTime startTime;
  final double totalDistanceMeters;
  final double totalTimerTime;
  final double averageSpeedMetersPerSecond;
  final double maxSpeedMetersPerSecond;
  final int averagePower;
  final int maxPower;
  final int averageHeartRate;
  final int maxHeartRate;
  final int averageCadence;
  final int totalCalories;
  final int totalAscent;
  final int totalDescent;
  final List<ElevationSample> elevationSamples;
  final List<RideLap> laps;
  final AIInsight insight;

  String get title {
    final trimmedUserTitle = userTitle?.trim();
    if (trimmedUserTitle != null && trimmedUserTitle.isNotEmpty) {
      return trimmedUserTitle;
    }

    final trimmedSourceTitle = sourceTitle?.trim();
    if (trimmedSourceTitle != null && trimmedSourceTitle.isNotEmpty) {
      return trimmedSourceTitle;
    }

    return generatedTitle;
  }

  String get generatedTitle {
    final hour = startTime.hour;
    final timePrefix = switch (hour) {
      >= 5 && < 10 => '晨间',
      >= 10 && < 14 => '午间',
      >= 14 && < 18 => '午后',
      _ => '夜间',
    };

    if (averagePower <= 130) {
      return '$timePrefix恢复骑';
    }
    if (averagePower >= 190) {
      return '$timePrefix阈值骑';
    }
    if (totalAscent >= 500) {
      return '$timePrefix爬升耐力骑';
    }
    if (distanceKilometers >= 50) {
      return '$timePrefix长距离耐力骑';
    }
    if (averageSpeedKilometersPerHour >= 27) {
      return '$timePrefix节奏骑';
    }
    return '$timePrefix骑行训练';
  }

  List<RideMetric> get metrics => [
        RideMetric(label: '平均速度', value: speed(averageSpeedMetersPerSecond), unit: 'km/h'),
        RideMetric(label: '最高速度', value: speed(maxSpeedMetersPerSecond), unit: 'km/h'),
        RideMetric(label: '平均功率', value: '$averagePower', unit: 'W'),
        RideMetric(label: '最高功率', value: '$maxPower', unit: 'W'),
        RideMetric(label: '平均心率', value: '$averageHeartRate', unit: 'bpm'),
        RideMetric(label: '最高心率', value: '$maxHeartRate', unit: 'bpm'),
        RideMetric(label: '平均踏频', value: '$averageCadence', unit: 'rpm'),
        RideMetric(label: '累计爬升', value: '$totalAscent', unit: 'm'),
        RideMetric(label: '累计下降', value: '$totalDescent', unit: 'm'),
        RideMetric(label: '消耗热量', value: '$totalCalories', unit: 'kcal'),
        RideMetric(label: '骑行时长', value: duration(totalTimerTime), unit: ''),
      ];

  String get headerDistanceKilometers => (totalDistanceMeters / 1000).toStringAsFixed(1);

  double get averageSpeedKilometersPerHour => averageSpeedMetersPerSecond * 3.6;

  double get distanceKilometers => totalDistanceMeters / 1000;

  RideSummary get summary => RideSummary(
        id: id,
        title: title,
        dateText: formatDateTime(startTime),
        distanceText: '$headerDistanceKilometers km',
        durationText: duration(totalTimerTime),
        averagePowerText: '$averagePower W',
        averageHeartRateText: '$averageHeartRate bpm',
        averageSpeedText: '${averageSpeedKilometersPerHour.toStringAsFixed(1)} km/h',
        accent: insight.highlight,
      );

  RideAnalysis copyWith({
    String? sourceTitle,
    Object? userTitle = _sentinel,
  }) {
    return RideAnalysis(
      id: id,
      sourceTitle: sourceTitle ?? this.sourceTitle,
      userTitle: identical(userTitle, _sentinel) ? this.userTitle : userTitle as String?,
      startTime: startTime,
      totalDistanceMeters: totalDistanceMeters,
      totalTimerTime: totalTimerTime,
      averageSpeedMetersPerSecond: averageSpeedMetersPerSecond,
      maxSpeedMetersPerSecond: maxSpeedMetersPerSecond,
      averagePower: averagePower,
      maxPower: maxPower,
      averageHeartRate: averageHeartRate,
      maxHeartRate: maxHeartRate,
      averageCadence: averageCadence,
      totalCalories: totalCalories,
      totalAscent: totalAscent,
      totalDescent: totalDescent,
      elevationSamples: elevationSamples,
      laps: laps,
      insight: insight,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'sourceTitle': sourceTitle,
      'userTitle': userTitle,
      'startTime': startTime.toIso8601String(),
      'totalDistanceMeters': totalDistanceMeters,
      'totalTimerTime': totalTimerTime,
      'averageSpeedMetersPerSecond': averageSpeedMetersPerSecond,
      'maxSpeedMetersPerSecond': maxSpeedMetersPerSecond,
      'averagePower': averagePower,
      'maxPower': maxPower,
      'averageHeartRate': averageHeartRate,
      'maxHeartRate': maxHeartRate,
      'averageCadence': averageCadence,
      'totalCalories': totalCalories,
      'totalAscent': totalAscent,
      'totalDescent': totalDescent,
      'elevationSamples': elevationSamples.map((sample) => sample.toJson()).toList(),
      'laps': laps.map((lap) => lap.toJson()).toList(),
      'insight': insight.toJson(),
    };
  }

  factory RideAnalysis.fromJson(Map<String, dynamic> json) {
    return RideAnalysis(
      id: (json['id'] as num?)?.toInt() ?? 0,
      sourceTitle: json['sourceTitle'] as String?,
      userTitle: json['userTitle'] as String?,
      startTime: DateTime.tryParse(json['startTime'] as String? ?? '') ?? DateTime.now(),
      totalDistanceMeters: (json['totalDistanceMeters'] as num?)?.toDouble() ?? 0,
      totalTimerTime: (json['totalTimerTime'] as num?)?.toDouble() ?? 0,
      averageSpeedMetersPerSecond:
          (json['averageSpeedMetersPerSecond'] as num?)?.toDouble() ?? 0,
      maxSpeedMetersPerSecond:
          (json['maxSpeedMetersPerSecond'] as num?)?.toDouble() ?? 0,
      averagePower: (json['averagePower'] as num?)?.toInt() ?? 0,
      maxPower: (json['maxPower'] as num?)?.toInt() ?? 0,
      averageHeartRate: (json['averageHeartRate'] as num?)?.toInt() ?? 0,
      maxHeartRate: (json['maxHeartRate'] as num?)?.toInt() ?? 0,
      averageCadence: (json['averageCadence'] as num?)?.toInt() ?? 0,
      totalCalories: (json['totalCalories'] as num?)?.toInt() ?? 0,
      totalAscent: (json['totalAscent'] as num?)?.toInt() ?? 0,
      totalDescent: (json['totalDescent'] as num?)?.toInt() ?? 0,
      elevationSamples: ((json['elevationSamples'] as List<dynamic>?) ?? [])
          .map((item) => ElevationSample.fromJson(item as Map<String, dynamic>))
          .toList(),
      laps: ((json['laps'] as List<dynamic>?) ?? [])
          .map((item) => RideLap.fromJson(item as Map<String, dynamic>))
          .toList(),
      insight: AIInsight.fromJson(
        (json['insight'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }
}

class RideMetric {
  const RideMetric({
    required this.label,
    required this.value,
    required this.unit,
  });

  final String label;
  final String value;
  final String unit;
}

class ElevationSample {
  const ElevationSample({
    required this.distanceKilometers,
    required this.altitudeMeters,
  });

  final double distanceKilometers;
  final double altitudeMeters;

  Map<String, dynamic> toJson() {
    return {
      'distanceKilometers': distanceKilometers,
      'altitudeMeters': altitudeMeters,
    };
  }

  factory ElevationSample.fromJson(Map<String, dynamic> json) {
    return ElevationSample(
      distanceKilometers: (json['distanceKilometers'] as num?)?.toDouble() ?? 0,
      altitudeMeters: (json['altitudeMeters'] as num?)?.toDouble() ?? 0,
    );
  }
}

class RideLap {
  const RideLap({
    required this.id,
    required this.totalDistanceMeters,
    required this.totalTimerTime,
    required this.averageSpeedMetersPerSecond,
    required this.averageHeartRate,
    required this.averagePower,
  });

  final int id;
  final double totalDistanceMeters;
  final double totalTimerTime;
  final double averageSpeedMetersPerSecond;
  final int averageHeartRate;
  final int averagePower;

  String get distanceLabel => '${(totalDistanceMeters / 1000).toStringAsFixed(2)}k';
  String get durationLabel => duration(totalTimerTime);
  String get speedLabel => speed(averageSpeedMetersPerSecond);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'totalDistanceMeters': totalDistanceMeters,
      'totalTimerTime': totalTimerTime,
      'averageSpeedMetersPerSecond': averageSpeedMetersPerSecond,
      'averageHeartRate': averageHeartRate,
      'averagePower': averagePower,
    };
  }

  factory RideLap.fromJson(Map<String, dynamic> json) {
    return RideLap(
      id: (json['id'] as num?)?.toInt() ?? 0,
      totalDistanceMeters: (json['totalDistanceMeters'] as num?)?.toDouble() ?? 0,
      totalTimerTime: (json['totalTimerTime'] as num?)?.toDouble() ?? 0,
      averageSpeedMetersPerSecond:
          (json['averageSpeedMetersPerSecond'] as num?)?.toDouble() ?? 0,
      averageHeartRate: (json['averageHeartRate'] as num?)?.toInt() ?? 0,
      averagePower: (json['averagePower'] as num?)?.toInt() ?? 0,
    );
  }
}

class AIInsight {
  const AIInsight({
    required this.title,
    required this.message,
    required this.highlight,
  });

  final String title;
  final String message;
  final String highlight;

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'message': message,
      'highlight': highlight,
    };
  }

  factory AIInsight.fromJson(Map<String, dynamic> json) {
    return AIInsight(
      title: json['title'] as String? ?? '训练洞察',
      message: json['message'] as String? ?? '',
      highlight: json['highlight'] as String? ?? '',
    );
  }
}

class RideSummary {
  const RideSummary({
    required this.id,
    required this.title,
    required this.dateText,
    required this.distanceText,
    required this.durationText,
    required this.averagePowerText,
    required this.averageHeartRateText,
    required this.averageSpeedText,
    required this.accent,
  });

  final int id;
  final String title;
  final String dateText;
  final String distanceText;
  final String durationText;
  final String averagePowerText;
  final String averageHeartRateText;
  final String averageSpeedText;
  final String accent;
}

class WeeklyProgress {
  const WeeklyProgress({
    required this.currentKilometers,
    required this.goalKilometers,
  });

  final double currentKilometers;
  final double goalKilometers;

  double get ratio {
    if (goalKilometers <= 0) {
      return 0;
    }
    return math.min(currentKilometers / goalKilometers, 1);
  }

  String get progressText =>
      '${currentKilometers.floor()}/${goalKilometers.floor()} km';
}

class HomeAiReport {
  const HomeAiReport({
    required this.text,
    required this.generatedAt,
    required this.fromTime,
    required this.toTime,
    required this.rideIds,
    required this.version,
  });

  final String text;
  final DateTime generatedAt;
  final DateTime fromTime;
  final DateTime toTime;
  final List<int> rideIds;
  final int version;

  Map<String, dynamic> toJson() => {
    'text': text,
    'generatedAt': generatedAt.toIso8601String(),
    'fromTime': fromTime.toIso8601String(),
    'toTime': toTime.toIso8601String(),
    'rideIds': rideIds,
    'version': version,
  };

  factory HomeAiReport.fromJson(Map<String, dynamic> json) {
    return HomeAiReport(
      text: json['text'] as String? ?? '',
      generatedAt: DateTime.tryParse(json['generatedAt'] as String? ?? '') ??
          DateTime.now(),
      fromTime:
          DateTime.tryParse(json['fromTime'] as String? ?? '') ?? DateTime.now(),
      toTime: DateTime.tryParse(json['toTime'] as String? ?? '') ?? DateTime.now(),
      rideIds: (json['rideIds'] as List<dynamic>? ?? const [])
          .map((item) => item as int)
          .toList(),
      version: (json['version'] as num?)?.toInt() ?? 0,
    );
  }
}

class HomeDashboard {
  const HomeDashboard({
    required this.weeklyProgress,
    required this.latestRide,
    required this.recentRides,
  });

  final WeeklyProgress weeklyProgress;
  final RideAnalysis latestRide;
  final List<RideAnalysis> recentRides;
}

class MockRideStore {
  static final analyses = [
    makeRide(
      id: 42,
      title: '海岸逆风骑行',
      start: '2026-03-19T07:30:00+08:00',
      totalDistanceMeters: 42850,
      totalTimerTime: 5460,
      averageSpeedMetersPerSecond: 7.6,
      maxSpeedMetersPerSecond: 14.8,
      averagePower: 182,
      maxPower: 512,
      averageHeartRate: 148,
      maxHeartRate: 182,
      averageCadence: 86,
      totalCalories: 1240,
      totalAscent: 620,
      totalDescent: 610,
      baseAltitude: 8,
      altitudeSlope: 0.6,
      lapCount: 8,
      insightMessage:
          '最后一段爬升功率维持得很稳定，即使遇到逆风，踏频也基本保持在舒适区间。',
      insightHighlight: '+3.8 功率效率',
    ),
    makeRide(
      id: 43,
      title: '阈值分组训练',
      start: '2026-03-17T19:10:00+08:00',
      totalDistanceMeters: 31420,
      totalTimerTime: 4220,
      averageSpeedMetersPerSecond: 7.4,
      maxSpeedMetersPerSecond: 13.1,
      averagePower: 196,
      maxPower: 338,
      averageHeartRate: 154,
      maxHeartRate: 176,
      averageCadence: 89,
      totalCalories: 978,
      totalAscent: 210,
      totalDescent: 208,
      baseAltitude: 16,
      altitudeSlope: 0.25,
      lapCount: 6,
      insightMessage:
          '整组阈值训练完成度不错，最后一组只有轻微掉功率，整体节奏控制得比较紧凑。',
      insightHighlight: '+12 FTP 负荷',
    ),
    makeRide(
      id: 44,
      title: '轻松恢复骑',
      start: '2026-03-15T08:20:00+08:00',
      totalDistanceMeters: 24060,
      totalTimerTime: 3940,
      averageSpeedMetersPerSecond: 6.1,
      maxSpeedMetersPerSecond: 9.7,
      averagePower: 118,
      maxPower: 204,
      averageHeartRate: 126,
      maxHeartRate: 149,
      averageCadence: 84,
      totalCalories: 610,
      totalAscent: 122,
      totalDescent: 120,
      baseAltitude: 9,
      altitudeSlope: 0.15,
      lapCount: 5,
      insightMessage:
          '恢复骑强度控制得很好，心率始终明显低于阈值区间，恢复目的达成得比较充分。',
      insightHighlight: '新鲜度 +9',
    ),
    makeRide(
      id: 45,
      title: '晨间节奏耐力骑',
      start: '2026-03-13T06:55:00+08:00',
      totalDistanceMeters: 56880,
      totalTimerTime: 7380,
      averageSpeedMetersPerSecond: 7.7,
      maxSpeedMetersPerSecond: 15.2,
      averagePower: 188,
      maxPower: 420,
      averageHeartRate: 150,
      maxHeartRate: 178,
      averageCadence: 90,
      totalCalories: 1430,
      totalAscent: 740,
      totalDescent: 733,
      baseAltitude: 24,
      altitudeSlope: 0.7,
      lapCount: 9,
      insightMessage:
          '中段节奏输出比较平滑，面对起伏路段时踏频控制也很稳定，有氧效率表现不错。',
      insightHighlight: '+5.1 有氧效率',
    ),
  ];

  static RideAnalysis makeRide({
    required int id,
    required String title,
    required String start,
    required double totalDistanceMeters,
    required double totalTimerTime,
    required double averageSpeedMetersPerSecond,
    required double maxSpeedMetersPerSecond,
    required int averagePower,
    required int maxPower,
    required int averageHeartRate,
    required int maxHeartRate,
    required int averageCadence,
    required int totalCalories,
    required int totalAscent,
    required int totalDescent,
    required double baseAltitude,
    required double altitudeSlope,
    required int lapCount,
    required String insightMessage,
    required String insightHighlight,
  }) {
    return RideAnalysis(
      id: id,
      sourceTitle: title,
      userTitle: null,
      startTime: DateTime.parse(start),
      totalDistanceMeters: totalDistanceMeters,
      totalTimerTime: totalTimerTime,
      averageSpeedMetersPerSecond: averageSpeedMetersPerSecond,
      maxSpeedMetersPerSecond: maxSpeedMetersPerSecond,
      averagePower: averagePower,
      maxPower: maxPower,
      averageHeartRate: averageHeartRate,
      maxHeartRate: maxHeartRate,
      averageCadence: averageCadence,
      totalCalories: totalCalories,
      totalAscent: totalAscent,
      totalDescent: totalDescent,
      elevationSamples: List.generate(40, (index) {
        return ElevationSample(
          distanceKilometers: index * 0.8,
          altitudeMeters:
              baseAltitude + math.sin(index / 4) * 25 + index * altitudeSlope,
        );
      }),
      laps: List.generate(lapCount, (index) {
        return RideLap(
          id: index + 1,
          totalDistanceMeters:
              math.max(totalDistanceMeters / lapCount + index * 180, 1500).toDouble(),
          totalTimerTime: totalTimerTime / lapCount + index * 24,
          averageSpeedMetersPerSecond:
              averageSpeedMetersPerSecond + index * 0.08,
          averageHeartRate: averageHeartRate + index,
          averagePower: averagePower + index * 4,
        );
      }),
      insight: AIInsight(
        title: '训练洞察',
        message: insightMessage,
        highlight: insightHighlight,
      ),
    );
  }
}

class FITImportException implements Exception {
  const FITImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

class FITImportService {
  static RideAnalysis parse({
    required Uint8List bytes,
    required int rideId,
    required String fileName,
  }) {
    final fitFile = FitDecoder(bytes).decode();
    final session = fitFile.getSessionMessages().firstOrNull;
    if (session == null) {
      throw const FITImportException('FIT 文件里缺少训练核心数据，暂时无法导入。');
    }

    final records = fitFile.getRecordMessages();
    final laps = fitFile.getLapMessages();

    final startTime =
        _decodeFitDateTime(_getRawField(session, 2)) ??
        records.firstOrNull?.timestamp?.toLocal() ??
        DateTime.now();

    final totalDistance = _getScaledField(session, 9, scale: 100) ?? 0;
    final totalTimerTime = _getScaledField(session, 8, scale: 1000) ?? 0;
    final averageSpeed = _getScaledField(session, 14, scale: 1000) ?? 0;
    final maxSpeed = _getScaledField(session, 15, scale: 1000) ?? 0;
    final averagePower = (_getRawField(session, 20) as num?)?.round() ?? 0;
    final maxPower = (_getRawField(session, 21) as num?)?.round() ?? 0;
    final averageHeartRate = (_getRawField(session, 16) as num?)?.round() ?? 0;
    final maxHeartRate = (_getRawField(session, 17) as num?)?.round() ?? 0;
    final averageCadence = (_getRawField(session, 18) as num?)?.round() ?? 0;
    final totalCalories = (_getRawField(session, 11) as num?)?.round() ?? 0;
    final totalAscent = (_getRawField(session, 22) as num?)?.round() ?? 0;
    final totalDescent = (_getRawField(session, 23) as num?)?.round() ?? 0;

    if (totalDistance <= 0 && totalTimerTime <= 0) {
      throw const FITImportException('FIT 文件里缺少训练核心数据，暂时无法导入。');
    }

    final elevationSamples = records
        .map((record) {
          final distance = _getScaledField(record, 5, scale: 100);
          final altitude =
              _decodeAltitude(_getRawField(record, 78)) ??
              _decodeAltitude(_getRawField(record, 2));

          if (distance == null || altitude == null) {
            return null;
          }

          return ElevationSample(
            distanceKilometers: distance / 1000,
            altitudeMeters: altitude,
          );
        })
        .nonNulls
        .toList();

    final parsedLaps = laps.indexed
        .map((entry) {
          final index = entry.$1;
          final lap = entry.$2;
          final lapDistance = _getScaledField(lap, 9, scale: 100) ?? 0;
          final lapTime = _getScaledField(lap, 8, scale: 1000) ?? 0;
          if (lapDistance <= 0 && lapTime <= 0) {
            return null;
          }

          return RideLap(
            id: index + 1,
            totalDistanceMeters: lapDistance,
            totalTimerTime: lapTime,
            averageSpeedMetersPerSecond:
                _getScaledField(lap, 13, scale: 1000) ?? 0,
            averageHeartRate: (_getRawField(lap, 15) as num?)?.round() ?? 0,
            averagePower: (_getRawField(lap, 19) as num?)?.round() ?? 0,
          );
        })
        .nonNulls
        .toList();

    final fallbackLaps = parsedLaps.isEmpty
        ? [
            RideLap(
              id: 1,
              totalDistanceMeters: totalDistance,
              totalTimerTime: totalTimerTime,
              averageSpeedMetersPerSecond: averageSpeed,
              averageHeartRate: averageHeartRate,
              averagePower: averagePower,
            ),
          ]
        : parsedLaps;

    final sourceTitle = _cleanFileName(fileName);

    return RideAnalysis(
      id: rideId,
      sourceTitle: sourceTitle,
      userTitle: null,
      startTime: startTime,
      totalDistanceMeters: totalDistance,
      totalTimerTime: totalTimerTime,
      averageSpeedMetersPerSecond: averageSpeed,
      maxSpeedMetersPerSecond: maxSpeed,
      averagePower: averagePower,
      maxPower: maxPower,
      averageHeartRate: averageHeartRate,
      maxHeartRate: maxHeartRate,
      averageCadence: averageCadence,
      totalCalories: totalCalories,
      totalAscent: totalAscent,
      totalDescent: totalDescent,
      elevationSamples: elevationSamples,
      laps: fallbackLaps,
      insight: const AIInsight(
        title: '训练洞察',
        message: '已成功从 FIT 文件导入训练记录。你现在可以先检查标题、分圈和基础指标，后续再叠加更深入的分析。',
        highlight: 'FIT 已导入',
      ),
    );
  }
}

String speed(double metersPerSecond) => (metersPerSecond * 3.6).toStringAsFixed(1);

String duration(double secondsValue) {
  final totalSeconds = secondsValue.round();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;

  if (hours > 0) {
    return '${hours}h ${minutes}m ${seconds}s';
  }
  if (minutes > 0) {
    return '${minutes}m ${seconds}s';
  }
  return '${seconds}s';
}

String formatDateTime(DateTime dateTime) {
  return '${dateTime.year}-${pad(dateTime.month)}-${pad(dateTime.day)} ${pad(dateTime.hour)}:${pad(dateTime.minute)}';
}

String pad(int value) => value.toString().padLeft(2, '0');

String formatDecimal(double value) {
  if (value.roundToDouble() == value) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(1);
}

int? clampInt(String text, int min, int max) {
  final parsed = int.tryParse(text.trim());
  if (parsed == null) {
    return null;
  }
  return parsed.clamp(min, max);
}

double? clampDouble(String text, double min, double max, int precision) {
  final parsed = double.tryParse(text.trim());
  if (parsed == null) {
    return null;
  }
  final clamped = parsed.clamp(min, max);
  final factor = math.pow(10, precision).toDouble();
  return (clamped * factor).round() / factor;
}

dynamic _getRawField(FitDataMessage message, int fieldNumber) {
  return message.getFieldByNumber(fieldNumber);
}

double? _getScaledField(
  FitDataMessage message,
  int fieldNumber, {
  required double scale,
  double offset = 0,
}) {
  final value = _getRawField(message, fieldNumber);
  if (value is! num) {
    return null;
  }
  return value.toDouble() / scale - offset;
}

double? _decodeAltitude(dynamic value) {
  if (value is! num) {
    return null;
  }
  return value.toDouble() / 5 - 500;
}

DateTime? _decodeFitDateTime(dynamic value) {
  if (value is! num) {
    return null;
  }
  const fitEpoch = 631065600;
  final unixTimestamp = fitEpoch + value.toInt();
  return DateTime.fromMillisecondsSinceEpoch(
    unixTimestamp * 1000,
    isUtc: true,
  ).toLocal();
}

String? _cleanFileName(String fileName) {
  final trimmed = fileName
      .replaceFirst(RegExp(r'\.[^.]+$'), '')
      .trim();
  return trimmed.isEmpty ? null : trimmed;
}

const _sentinel = Object();
