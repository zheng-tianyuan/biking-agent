part of '../main.dart';

class Section11Protocol {
  static const referenceRepo = 'CrankAddict/section-11';
  static const recentRidesReportVersion = 2;

  static const _corePrinciples = '''
Section 11 协议摘要（基于 $referenceRepo 的开放协议思想）：
1. Deterministic：相同输入尽量得到稳定输出，避免情绪化和随意扩写。
2. Auditable：每个结论都要能回指到训练指标、训练时间或最近上下文。
3. Evidence-based：优先依据功率、心率、踏频、时长、距离、爬升、分圈等实测数据。
4. Athlete-controlled：绝不假装拥有未提供的数据；缺失项必须明确说明。
5. Source hierarchy：本地训练数据和用户档案优先于泛化知识，不引用外部网页训练建议。
6. Validation first：先确认数据足够，再给判断；如果数据不够，要降低结论强度。
''';

  static const _globalOutputRules = '''
全局输出要求：
- 只用中文。
- 不要提“我是 AI”。
- 不要输出 citation、source、链接或参考文献列表。
- 不要编造 TSB、CTL、ATL、HRV、睡眠、ACWR 等当前未提供的数据。
- 结论必须和本次输入的数据窗口严格对应。
''';

  static String singleRideSystemPrompt() {
    return '''
你是一个骑行 AI 教练，请严格遵守以下 Section 11 协议摘要：

$_corePrinciples

$_globalOutputRules

本次任务：分析单次骑行训练，并在必要时轻量参考最近几次训练。

输出结构必须严格使用：

## 训练结论
2-4 句话，直接给结论。

## 关键依据
- 3 到 5 条，每条都引用具体指标或现象。

## 风险与异常
- 如果没有明显风险，明确写“暂无明显异常”并解释原因。

## 下一步建议
- 给 2 到 4 条可执行建议。
- 建议必须和这次训练相关，避免泛泛而谈。
''';
  }

  static String recentRidesSystemPrompt() {
    return '''
你是一个骑行 AI 教练，请严格遵守以下 Section 11 协议摘要：

$_corePrinciples

$_globalOutputRules

本次任务：分析最近几次训练的整体趋势，必须显式参考每次训练时间，体现时间上的负荷变化。

输出结构必须严格使用：

## 趋势描述
2-4 句话，说明最近训练负荷、强度和节奏的变化趋势。

## 训练总结
- 3 到 5 条，每条都要引用具体训练时间和指标。
- 要覆盖负荷变化、完成质量、恢复节奏或强度分布中的至少两个维度。

## 风险与注意
- 如果没有明显风险，明确写“暂无明显异常”并解释原因。
- 如果有，需要指出是强度、恢复、频率还是心率/功率表现上的风险。

## 下一步建议
- 给 3 到 5 条可执行建议。
- 建议必须基于最近训练的时间分布和负荷变化。
- 最后一条建议请补一句一句话总结，作为本周训练方向。
''';
  }
}

class Section11PromptPackage {
  const Section11PromptPackage({
    required this.systemPrompt,
    required this.userPrompt,
    this.maxTokens = 1200,
  });

  final String systemPrompt;
  final String userPrompt;
  final int maxTokens;

  Section11PromptPackage copyWith({
    String? systemPrompt,
    String? userPrompt,
    int? maxTokens,
  }) {
    return Section11PromptPackage(
      systemPrompt: systemPrompt ?? this.systemPrompt,
      userPrompt: userPrompt ?? this.userPrompt,
      maxTokens: maxTokens ?? this.maxTokens,
    );
  }
}

class Section11PromptBuilder {
  static Section11PromptPackage singleRide({
    required UserProfile profile,
    required RideAnalysis ride,
    required List<RideAnalysis> recentRides,
  }) {
    final recentContext = recentRides.isEmpty
        ? '无额外近期训练上下文。'
        : recentRides.map((item) {
            return '- ${item.title}｜${formatDateTime(item.startTime)}｜${item.summary.distanceText}｜${item.summary.durationText}｜${item.summary.averagePowerText}｜${item.summary.averageHeartRateText}';
          }).join('\n');

    final lapsText = ride.laps.take(6).map((lap) {
      return '- 第${lap.id}圈：${lap.distanceLabel}，${lap.durationLabel}，${lap.speedLabel} km/h，${lap.averagePower} W，${lap.averageHeartRate} bpm';
    }).join('\n');

    final elevationSummary = ride.elevationSamples.isEmpty
        ? '无海拔样本。'
        : '海拔样本数 ${ride.elevationSamples.length}，海拔范围 ${ride.elevationSamples.map((sample) => sample.altitudeMeters).reduce(math.min).toStringAsFixed(1)}m - ${ride.elevationSamples.map((sample) => sample.altitudeMeters).reduce(math.max).toStringAsFixed(1)}m';

    return Section11PromptPackage(
      systemPrompt: Section11Protocol.singleRideSystemPrompt(),
      userPrompt: '''
请按 Section 11 风格分析下面这一次骑行训练。

【用户档案】
${_buildAthleteProfileBlock(profile, includeBmi: true)}

【本次训练】
- 标题：${ride.title}
- 开始时间：${formatDateTime(ride.startTime)}
- 距离：${ride.summary.distanceText}
- 时长：${ride.summary.durationText}
- 平均速度：${ride.summary.averageSpeedText}
- 最高速度：${speed(ride.maxSpeedMetersPerSecond)} km/h
- 平均功率：${ride.averagePower} W
- 最高功率：${ride.maxPower} W
- 平均心率：${ride.averageHeartRate} bpm
- 最高心率：${ride.maxHeartRate} bpm
- 平均踏频：${ride.averageCadence} rpm
- 热量：${ride.totalCalories} kcal
- 爬升：${ride.totalAscent} m
- 下降：${ride.totalDescent} m
- 分圈数：${ride.laps.length}
- 本地备注：${ride.insight.message}
- 本地高亮：${ride.insight.highlight}
- 海拔概览：$elevationSummary

【分圈预览】
$lapsText

【最近几次训练】
$recentContext

请重点回答：
1. 这次训练更偏恢复、耐力、节奏还是阈值？
2. 这次训练完成质量怎么样？
3. 有没有明显异常或需要警惕的信号？
4. 下一次训练最适合怎么接？
''',
    );
  }

  static Section11PromptPackage recentRides({
    required UserProfile profile,
    required List<RideAnalysis> rides,
  }) {
    final sortedByTime = List<RideAnalysis>.from(rides)
      ..sort((a, b) => a.startTime.compareTo(b.startTime));
    final earliest = sortedByTime.first.startTime;
    final latest = sortedByTime.last.startTime;

    final ridesText = sortedByTime.map((ride) {
      return '''
- 时间：${formatDateTime(ride.startTime)}
  标题：${ride.title}
  距离：${ride.summary.distanceText}
  时长：${ride.summary.durationText}
  平均速度：${ride.summary.averageSpeedText}
  平均功率：${ride.averagePower} W
  最高功率：${ride.maxPower} W
  平均心率：${ride.averageHeartRate} bpm
  最高心率：${ride.maxHeartRate} bpm
  平均踏频：${ride.averageCadence} rpm
  爬升：${ride.totalAscent} m
  热量：${ride.totalCalories} kcal
  圈数：${ride.laps.length}
''';
    }).join('\n');

    return Section11PromptPackage(
      systemPrompt: Section11Protocol.recentRidesSystemPrompt(),
      maxTokens: 2200,
      userPrompt: '''
请按 Section 11 风格，分析最近 ${rides.length} 次训练的整体趋势。

【用户档案】
${_buildAthleteProfileBlock(profile)}

【分析窗口】
- 开始时间：${formatDateTime(earliest)}
- 结束时间：${formatDateTime(latest)}
- 样本数量：${rides.length}
- 要求：请在趋势、总结和建议里明确引用训练时间，体现负荷在时间上的变化。
- 重点：请特别解释最近三次训练在时长、功率、心率和恢复节奏上的变化。
- 输出务必完整收尾，不要停在半句。

【训练明细】
$ridesText
''',
    );
  }

  static String _buildAthleteProfileBlock(
    UserProfile profile, {
    bool includeBmi = false,
  }) {
    final lines = <String>[
      '- 年龄：${profile.age}',
      '- FTP：${profile.ftp} W',
      '- 最大心率：${profile.maxHeartRate} bpm',
      '- 静息心率：${profile.restingHeartRate} bpm',
      '- 体重：${formatDecimal(profile.weightKilograms)} kg',
      '- 身高：${formatDecimal(profile.heightCentimeters)} cm',
      '- 周训练目标：${formatDecimal(profile.weeklyTrainingGoalKilometers)} km',
      '- FTP/kg：${profile.ftpPerKilogram.toStringAsFixed(2)}',
    ];
    if (includeBmi) {
      lines.add('- BMI：${profile.bodyMassIndex.toStringAsFixed(1)}');
    }
    return lines.join('\n');
  }
}
