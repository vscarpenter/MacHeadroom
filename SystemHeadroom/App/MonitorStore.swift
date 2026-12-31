import AppKit
import Foundation
import Observation
import ServiceManagement

/// Holds the latest top-10 lists and system summary for the popover.
/// SamplerService and GroupingEngine do the real work; this just orchestrates
/// the tick, pulls live app metadata from NSWorkspace, and republishes.
@MainActor
@Observable
final class MonitorStore {
  private enum DefaultsKey {
    static let samplingInterval = "samplingInterval"
    static let perCoreConvention = "perCoreConvention"
    static let showsMenuBarText = "showsMenuBarText"
    static let usesPorcelainAppearance = "usesPorcelainAppearance"
    static let legacyMaxHeadroomModeEnabled = "maxHeadroomModeEnabled"
    static let cpuAlertsEnabled = "cpuAlertsEnabled"
    static let cpuAlertThresholdPercent = "cpuAlertThresholdPercent"
    static let cpuAlertSustainSeconds = "cpuAlertSustainSeconds"
  }

  private(set) var topCPUGroups: [AppGroup] = []
  private(set) var topMemoryGroups: [AppGroup] = []
  /// nil before the first sample or when ports are unavailable (sysctl or
  /// parse failure); `lastUpdated` tells the two apart. [] = genuinely
  /// nothing listening.
  private(set) var portGroups: [PortGroup]?
  /// nil when no GPU reported utilization: an unsupported Mac or a
  /// virtual machine. Also nil before the first sample; `lastUpdated`
  /// tells the two apart.
  private(set) var gpu: GPUSample?
  /// nil until a second sample gives the GPU counters a delta.
  private(set) var topGPUApps: [GPUAppUsage]?
  /// Drives only, startup volume first. Empty when none could be read.
  private(set) var volumes: [VolumeSnapshot] = []
  /// Keyed by physical disk. A disk is absent until its second sample.
  private(set) var diskActivity: [String: DiskActivity] = [:]
  /// Always empty in the sandboxed build, which may not read SMART.
  private(set) var driveHealth: [DriveHealth] = []
  /// nil in the sandboxed build, which may not read the SMC, and on a
  /// Mac that reports no temperature key.
  private(set) var temperature: TemperatureReading?
  /// Live network throughput across active physical interfaces.
  private(set) var networkThroughput: NetworkThroughput?
  /// Battery and power telemetry on portable Macs; nil on desktop Macs.
  private(set) var power: PowerSnapshot?
  private(set) var systemSummary = SystemSummary(
    cpuPercent: nil, memoryUsedBytes: 0, memoryTotalBytes: 0)
  private(set) var processMemoryMetric = ProcessMemoryMetric.current
  private(set) var lastUpdated: Date?
  /// Loopback names from /etc/hosts, read asynchronously each time the popover
  /// opens. Port rows on 80 or 443 offer them as Open and Copy targets.
  private(set) var localHostnames: [String] = []
  private(set) var isRefreshing = false
  private(set) var launchAtLoginMessage: String?
  private(set) var notificationsDenied = false

  static let samplingIntervalRange: ClosedRange<TimeInterval> = 1...3600

  static func clampedSamplingInterval(_ value: TimeInterval) -> TimeInterval {
    guard value.isFinite, value > 0 else { return 5 }
    return min(max(value, samplingIntervalRange.lowerBound), samplingIntervalRange.upperBound)
  }

  @ObservationIgnored private var _samplingInterval: TimeInterval

  var samplingInterval: TimeInterval {
    get {
      access(keyPath: \.samplingInterval)
      return _samplingInterval
    }
    set {
      let clamped = Self.clampedSamplingInterval(newValue)
      guard clamped != _samplingInterval else { return }
      withMutation(keyPath: \.samplingInterval) {
        _samplingInterval = clamped
      }
      defaults.set(clamped, forKey: DefaultsKey.samplingInterval)
      guard timerTask != nil else { return }
      stop()
      start(resumingAfterPause: false)
    }
  }

  var cpuConvention: CPUConvention {
    didSet {
      defaults.set(
        cpuConvention == .perCore, forKey: DefaultsKey.perCoreConvention)
      guard cpuConvention != oldValue, isPopoverOpen else { return }
      scheduleOnDemandRefresh(scope: .full)
    }
  }

  /// Off by default per the brief. Turning this on keeps sampling alive even
  /// while the popover is closed, since the menu bar label needs live data.
  var showsMenuBarText: Bool {
    didSet {
      defaults.set(showsMenuBarText, forKey: DefaultsKey.showsMenuBarText)
      if showsMenuBarText {
        start()
      } else {
        stopIfIdle()
      }
    }
  }

  /// Off by default. On, it asks macOS once for notification permission
  /// and keeps sampling alive while the popover is closed, like the menu
  /// bar percent does, so a runaway app is caught with nothing open.
  var cpuAlertsEnabled: Bool {
    didSet {
      defaults.set(cpuAlertsEnabled, forKey: DefaultsKey.cpuAlertsEnabled)
      if cpuAlertsEnabled {
        alertDelivery.requestAuthorization { [weak self] in
          guard let self, self.cpuAlertsEnabled else { return }
          Task { [weak self] in await self?.refreshNotificationStatus() }
        }
        if timerTask == nil {
          start()
        } else if !isPopoverOpen, !oldValue {
          // Already running at `.hostCPUOnly` for menu bar text; restart so
          // `.processesAndHost` begins right away and receives a quick follow-up.
          stop()
          start(resumingAfterPause: false)
        }
      } else {
        alertTracker = CPUAlertTracker()
        notificationsDenied = false
        stopIfIdle()
      }
    }
  }

  /// Percent of one core, the way Activity Monitor counts, whatever
  /// convention the list displays: under machine capacity one saturated
  /// core is about 7% on a 14-core Mac, which no sensible threshold
  /// would catch.
  var cpuAlertThresholdPercent: Int {
    didSet {
      defaults.set(cpuAlertThresholdPercent, forKey: DefaultsKey.cpuAlertThresholdPercent)
    }
  }

  var cpuAlertSustainSeconds: Int {
    didSet {
      defaults.set(cpuAlertSustainSeconds, forKey: DefaultsKey.cpuAlertSustainSeconds)
    }
  }

  /// Whether the sampling timer is running; the start and stop rules
  /// above are what the tests pin.
  var isSampling: Bool { timerTask != nil }

  /// Porcelain Native is the default presentation. Users can still select
  /// the classic compact view without changing sampling or measurements.
  var usesPorcelainAppearance: Bool {
    didSet {
      defaults.set(usesPorcelainAppearance, forKey: DefaultsKey.usesPorcelainAppearance)
    }
  }

  @ObservationIgnored private var _launchAtLogin = false

  var launchAtLogin: Bool {
    get {
      access(keyPath: \.launchAtLogin)
      return _launchAtLogin
    }
    set {
      guard newValue != _launchAtLogin else { return }
      let status = SMAppService.mainApp.status
      if newValue, status == .enabled {
        setLaunchAtLoginValue(true, message: nil, forceNotify: true)
        return
      }
      if !newValue, status == .notRegistered {
        setLaunchAtLoginValue(false, message: nil, forceNotify: true)
        return
      }
      do {
        if newValue {
          try SMAppService.mainApp.register()
        } else {
          try SMAppService.mainApp.unregister()
        }
        applyLaunchAtLoginStatus(SMAppService.mainApp.status, forceNotify: true)
      } catch {
        applyLaunchAtLoginStatus(
          SMAppService.mainApp.status,
          errorMessage: error.localizedDescription,
          forceNotify: true)
      }
    }
  }

  let canTerminate: Bool
  let canReadDriveHealth: Bool
  let canReadTemperature: Bool
  let hasBatteryHardware: Bool
  var terminationCapability: TerminationCapability { canTerminate ? .available : .sandboxed }

  /// Tabs shown in the popover: 5 on desktop Macs, 6 (with Power) on laptops.
  var visibleTabs: [PopoverTab] {
    PopoverTab.visibleTabs(hasBattery: hasBatteryHardware || power != nil)
  }

  var samplingScope: SamplingScope {
    if isPopoverOpen { return .full }
    return cpuAlertsEnabled ? .processesAndHost : .hostCPUOnly
  }

  private let terminator: ProcessTerminator
  private let sampler: SamplerService
  private let defaults: UserDefaults
  private let alertDelivery: AlertDelivery
  private let hostnamesReader: @Sendable () -> [String]?
  private let topListLimit = 10
  private var timerTask: Task<Void, Never>?
  private var refreshTask: Task<Bool, Never>?
  private var onDemandRefreshTask: Task<Void, Never>?
  private var inFlightScope: SamplingScope?
  private var inFlightConvention: CPUConvention?
  private var hostnamesTask: Task<Void, Never>?
  private var terminationRefreshTask: Task<Void, Never>?
  private var refreshGeneration: UInt64 = 0
  private var pauseEpoch: UInt64 = 0
  private var isPopoverOpen = false
  private var alertTracker = CPUAlertTracker()
  /// Set whenever sampling starts after being stopped and cleared once a
  /// matching tick completes. The sampler then primes its GPU and disk
  /// deltas again rather than measure across however long sampling was stopped.
  private var resumesAfterPause = true

  private var needsBackgroundSampling: Bool {
    showsMenuBarText || cpuAlertsEnabled
  }

  init(
    sampler: SamplerService = SamplerService(),
    defaults: UserDefaults = .standard,
    capability: TerminationCapability = .current,
    terminator: ProcessTerminator = .live(),
    alertDelivery: AlertDelivery = NotificationAlertDelivery(),
    hostnamesReader: @escaping @Sendable () -> [String]? = { HostsFile.readLoopbackNames() },
    driveHealthCapability: DriveHealthCapability = .current,
    temperatureCapability: TemperatureCapability = .current,
    hasBatteryHardware: Bool = PowerSampler.hasBattery()
  ) {
    self.canTerminate = capability == .available
    self.canReadDriveHealth = driveHealthCapability == .available
    self.canReadTemperature = temperatureCapability == .available
    self.hasBatteryHardware = hasBatteryHardware
    self.terminator = terminator
    self.sampler = sampler
    self.defaults = defaults
    self.alertDelivery = alertDelivery
    self.hostnamesReader = hostnamesReader
    _samplingInterval = Self.clampedSamplingInterval(
      defaults.double(forKey: DefaultsKey.samplingInterval))
    cpuConvention =
      defaults.bool(forKey: DefaultsKey.perCoreConvention) ? .perCore : .machineCapacity
    showsMenuBarText = defaults.bool(forKey: DefaultsKey.showsMenuBarText)
    cpuAlertsEnabled = defaults.bool(forKey: DefaultsKey.cpuAlertsEnabled)
    let storedThreshold = defaults.integer(forKey: DefaultsKey.cpuAlertThresholdPercent)
    cpuAlertThresholdPercent = storedThreshold > 0 ? storedThreshold : 90
    let storedSustain = defaults.integer(forKey: DefaultsKey.cpuAlertSustainSeconds)
    cpuAlertSustainSeconds = storedSustain > 0 ? storedSustain : 60
    if let storedAppearance = defaults.object(
      forKey: DefaultsKey.usesPorcelainAppearance
    ) as? Bool {
      usesPorcelainAppearance = storedAppearance
    } else if let legacyAppearance = defaults.object(
      forKey: DefaultsKey.legacyMaxHeadroomModeEnabled
    ) as? Bool {
      usesPorcelainAppearance = legacyAppearance
      defaults.set(legacyAppearance, forKey: DefaultsKey.usesPorcelainAppearance)
    } else {
      usesPorcelainAppearance = true
    }
    // Property observers don't run during init, and querying SMAppService does
    // synchronous XPC, so Settings refreshes login-item status when it opens.
    if needsBackgroundSampling {
      start()
    }
  }

  func refreshLaunchAtLoginStatus() {
    applyLaunchAtLoginStatus(SMAppService.mainApp.status)
  }

  func refreshNotificationStatus() async {
    notificationsDenied = await alertDelivery.isAuthorizationDenied()
  }

  func refreshLocalHostnames() async {
    let reader = hostnamesReader
    let names = await Task.detached(priority: .utility) {
      reader() ?? []
    }.value
    guard !Task.isCancelled else { return }
    localHostnames = names
  }

  private func applyLaunchAtLoginStatus(
    _ status: SMAppService.Status,
    errorMessage: String? = nil,
    forceNotify: Bool = false
  ) {
    switch status {
    case .enabled:
      setLaunchAtLoginValue(true, message: nil, forceNotify: forceNotify)
    case .requiresApproval:
      setLaunchAtLoginValue(
        true,
        message: "Approve System Headroom in System Settings → General → Login Items & Extensions.",
        forceNotify: forceNotify)
    case .notRegistered:
      setLaunchAtLoginValue(false, message: errorMessage, forceNotify: forceNotify)
    case .notFound:
      setLaunchAtLoginValue(
        false,
        message: errorMessage ?? "Login item unavailable until the app is installed in Applications.",
        forceNotify: forceNotify)
    @unknown default:
      setLaunchAtLoginValue(false, message: errorMessage, forceNotify: forceNotify)
    }
  }

  private func setLaunchAtLoginValue(
    _ value: Bool,
    message: String?,
    forceNotify: Bool = false
  ) {
    if _launchAtLogin != value || forceNotify {
      withMutation(keyPath: \.launchAtLogin) {
        _launchAtLogin = value
      }
    }
    if launchAtLoginMessage != message {
      launchAtLoginMessage = message
    }
  }

  /// Sample immediately on open, per the brief. Starting the timer already
  /// refreshes at once; when the loop was running a narrower background scope,
  /// restart it so hardware deltas re-prime and receive a quick follow-up tick.
  func popoverDidAppear() {
    let previousScope = samplingScope
    isPopoverOpen = true
    hostnamesTask?.cancel()
    hostnamesTask = Task { [weak self] in await self?.refreshLocalHostnames() }
    if timerTask == nil {
      start()
    } else if previousScope != .full {
      stop()
      start(resumingAfterPause: true)
    } else {
      scheduleOnDemandRefresh(scope: .full)
    }
  }

  func popoverDidDisappear() {
    isPopoverOpen = false
    hostnamesTask?.cancel()
    hostnamesTask = nil
    stopIfIdle()
  }

  private func scheduleOnDemandRefresh(scope: SamplingScope) {
    onDemandRefreshTask?.cancel()
    onDemandRefreshTask = Task { [weak self] in
      await self?.refreshNow(scope: scope)
    }
  }

  func refreshNow(scope: SamplingScope = .full) async {
    while let inFlight = refreshTask {
      let startedConvention = inFlightConvention
      let coversScope = inFlightScope.map { $0 >= scope } ?? false
      let applied = await inFlight.value
      guard !Task.isCancelled else { return }
      if coversScope, applied, startedConvention == cpuConvention { return }
    }
    refreshGeneration &+= 1
    let generation = refreshGeneration
    let resuming = resumesAfterPause
    let epoch = pauseEpoch
    let convention = cpuConvention
    isRefreshing = true
    inFlightScope = scope
    inFlightConvention = convention
    let task = Task<Bool, Never> { [weak self] in
      guard let self else { return false }
      defer {
        if self.refreshGeneration == generation {
          self.refreshTask = nil
          self.inFlightScope = nil
          self.inFlightConvention = nil
          self.isRefreshing = false
        }
      }
      let tick = await self.sampler.tick(
        convention: convention, resumingAfterPause: resuming, scope: scope)
      guard !Task.isCancelled, self.refreshGeneration == generation else { return false }
      if scope == .full, self.pauseEpoch == epoch {
        self.resumesAfterPause = false
      }
      self.apply(tick: tick)
      return true
    }
    refreshTask = task
    _ = await task.value
  }

  private func apply(tick: MonitorTick) {
    switch tick.scope {
    case .hostCPUOnly:
      systemSummary = SystemSummary(
        cpuPercent: tick.system.cpuPercent,
        memoryUsedBytes: systemSummary.memoryUsedBytes,
        memoryTotalBytes: systemSummary.memoryTotalBytes,
        memoryPressure: systemSummary.memoryPressure,
        swapUsedBytes: systemSummary.swapUsedBytes,
        thermalState: tick.system.thermalState)
    case .processesAndHost:
      let metadata = Self.currentAppMetadata()
      let groups = GroupingEngine.group(measurements: tick.processes, metadataByPID: metadata)
      topCPUGroups = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: topListLimit)
      topMemoryGroups = GroupingEngine.topGroups(
        from: groups, by: { Double($0.memoryBytes) }, limit: topListLimit)
      systemSummary = SystemSummary(
        cpuPercent: tick.system.cpuPercent,
        memoryUsedBytes: systemSummary.memoryUsedBytes,
        memoryTotalBytes: systemSummary.memoryTotalBytes,
        memoryPressure: systemSummary.memoryPressure,
        swapUsedBytes: systemSummary.swapUsedBytes,
        thermalState: tick.system.thermalState)
      processMemoryMetric = tick.processMemoryMetric
      evaluateAlerts(
        groups: groups, convention: tick.convention,
        logicalCoreCount: tick.logicalCoreCount, now: SuspendingClock.now)
    case .full:
      let metadata = Self.currentAppMetadata()
      let groups = GroupingEngine.group(measurements: tick.processes, metadataByPID: metadata)

      topCPUGroups = GroupingEngine.topGroups(from: groups, by: \.cpuPercent, limit: topListLimit)
      topMemoryGroups = GroupingEngine.topGroups(
        from: groups, by: { Double($0.memoryBytes) }, limit: topListLimit)
      portGroups = PortGroupBuilder.build(
        sockets: tick.sockets, groups: groups,
        fallbackNamesByPID: tick.socketFallbackNames)
      gpu = tick.gpu
      topGPUApps = tick.gpu?.processPercents.map { percents in
        GPUUsageBuilder.build(
          percentByPID: percents, groups: groups,
          fallbackNamesByPID: tick.gpu?.processNames ?? [:], limit: topListLimit)
      }
      volumes = tick.volumes
      diskActivity = tick.diskActivity
      driveHealth = tick.driveHealth
      temperature = tick.temperature
      networkThroughput = tick.networkThroughput
      power = tick.power
      systemSummary = tick.system
      processMemoryMetric = tick.processMemoryMetric
      lastUpdated = Date()
      evaluateAlerts(
        groups: groups, convention: tick.convention,
        logicalCoreCount: tick.logicalCoreCount, now: SuspendingClock.now)
    }
  }

  /// True while something on screen has one sample and needs two: CPU
  /// percents, the GPU app ranking, or disk throughput. The loop below
  /// answers it with one quick follow-up sample. A driver that reports
  /// no per-app GPU time has nothing to wait for.
  var awaitsSecondSample: Bool {
    awaitsSecondSample(for: .full)
  }

  func awaitsSecondSample(for scope: SamplingScope) -> Bool {
    if systemSummary.cpuPercent == nil { return true }
    if scope >= .processesAndHost, !topMemoryGroups.isEmpty, topCPUGroups.isEmpty { return true }
    guard scope == .full else { return false }
    if let gpu, gpu.reportsProcessUsage, topGPUApps == nil { return true }
    let hasCountedDisk = volumes.contains { $0.physicalDisk != nil }
    return hasCountedDisk && diskActivity.isEmpty
  }

  /// Internal so a test can drive it with fixture groups and a fixed
  /// clock. The convention and core count come from the tick that
  /// produced the groups, not from the preference, which can change
  /// while the sampler is mid-sweep.
  func evaluateAlerts(
    groups: [AppGroup],
    convention: CPUConvention,
    logicalCoreCount: Int,
    now: SuspendingClock.Instant
  ) {
    guard cpuAlertsEnabled else { return }
    let policy = CPUAlertPolicy(
      thresholdPercentOfCore: cpuAlertThresholdPercent,
      sustainSeconds: cpuAlertSustainSeconds)
    let candidates = Self.candidates(
      from: groups, convention: convention, logicalCoreCount: logicalCoreCount)
    let measuredKeys = Set(candidates.map(\.groupKey))
    let unmeasuredKeys = Set(
      groups.compactMap { group -> String? in
        guard group.cpuPercent == nil else { return nil }
        let key = Self.alertKey(for: group)
        return measuredKeys.contains(key) ? nil : key
      })
    for alert in alertTracker.observe(
      candidates, at: now, policy: policy, unmeasuredKeys: unmeasuredKeys)
    {
      alertDelivery.deliver(alert)
    }
  }

  private static func alertKey(for group: AppGroup) -> String {
    group.bundleIdentifier ?? "name:\(group.name)"
  }

  /// A group with no CPU reading yet (the priming tick) is not a
  /// candidate; `evaluateAlerts` passes its key as unmeasured so a nil
  /// sample does not end a live episode early.
  /// The list keys a bundle-less process by pid so two `node` servers
  /// get two rows, but the cooldown is per app as the user sees it, so
  /// a bundle-less process alerts by name. Same-name processes merge at
  /// the higher reading, so one episode lasts while any of them is over
  /// the threshold.
  static func candidates(
    from groups: [AppGroup], convention: CPUConvention, logicalCoreCount: Int
  ) -> [CPUAlertCandidate] {
    var order: [String] = []
    var byKey: [String: CPUAlertCandidate] = [:]
    for group in groups {
      guard let percent = group.cpuPercent, percent.isFinite else { continue }
      let percentOfCore =
        convention == .machineCapacity ? percent * Double(logicalCoreCount) : percent
      guard percentOfCore.isFinite else { continue }
      let key = alertKey(for: group)
      if let existing = byKey[key] {
        guard percentOfCore > existing.percentOfCore else { continue }
        byKey[key] = CPUAlertCandidate(
          groupKey: key, name: existing.name, percentOfCore: percentOfCore)
      } else {
        order.append(key)
        byKey[key] = CPUAlertCandidate(
          groupKey: key, name: group.name, percentOfCore: percentOfCore)
      }
    }
    return order.compactMap { byKey[$0] }
  }

  /// Termination feedback is the next sample: the row disappearing (or
  /// not) tells the truth better than a result state machine would.
  func quit(_ group: AppGroup) {
    performTermination { terminator.quit(group) }
  }

  func forceQuit(_ group: AppGroup) {
    performTermination { terminator.forceQuit(group) }
  }

  private func performTermination(_ action: () -> TerminationOutcome) {
    guard canTerminate else { return }
    let outcome = action()
    switch outcome {
    case .requestedAppQuit, .signaled, .processGone, .staleIdentity:
      break
    case .appRefused, .signalFailed:
      return
    }
    guard isPopoverOpen || needsBackgroundSampling else { return }
    terminationRefreshTask?.cancel()
    terminationRefreshTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      await self?.refreshIfActive()
    }
  }

  private func refreshIfActive() async {
    guard isPopoverOpen || needsBackgroundSampling else { return }
    await refreshNow(scope: samplingScope)
  }

  private func start(resumingAfterPause: Bool = true) {
    guard timerTask == nil else { return }
    if resumingAfterPause {
      pauseEpoch &+= 1
      self.resumesAfterPause = true
    }
    timerTask = Task { [weak self] in
      // The first tick after a start only primes a baseline (every
      // delta needs two samples): CPU on launch, and the GPU and disk
      // deltas on every restart. Follow it with one quick sample so
      // real data lands in about a second instead of a full interval
      // later. Once only: if a reading ever failed outright, this must
      // not tighten the loop to 1s forever.
      var usedQuickFollowUp = false
      while !Task.isCancelled {
        // Keep `self` weak across `Task.sleep` so a dropped store can deinit.
        guard let (delay, used) = await self?.runTimerStep(usedQuickFollowUp: usedQuickFollowUp),
          !Task.isCancelled
        else { return }
        usedQuickFollowUp = used
        try? await Task.sleep(for: .seconds(delay))
      }
    }
  }

  private func runTimerStep(usedQuickFollowUp: Bool) async -> (TimeInterval, Bool)? {
    let scope = samplingScope
    await refreshNow(scope: scope)
    guard !Task.isCancelled else { return nil }
    if !usedQuickFollowUp, awaitsSecondSample(for: scope) {
      return (min(1, samplingInterval), true)
    }
    return (samplingInterval, usedQuickFollowUp)
  }

  private func stop() {
    timerTask?.cancel()
    timerTask = nil
    onDemandRefreshTask?.cancel()
    onDemandRefreshTask = nil
    refreshTask?.cancel()
    refreshTask = nil
    inFlightScope = nil
    inFlightConvention = nil
    isRefreshing = false
    terminationRefreshTask?.cancel()
    terminationRefreshTask = nil
    refreshGeneration &+= 1
  }

  /// Sampling stays alive while anything needs it: the open popover, the
  /// menu bar percent, or alerts.
  private func stopIfIdle() {
    guard !isPopoverOpen, !needsBackgroundSampling else { return }
    stop()
  }

  private static func currentAppMetadata() -> [Int32: AppMetadata] {
    metadataTable(
      from: NSWorkspace.shared.runningApplications.map { app in
        AppMetadata(
          pid: app.processIdentifier,
          bundleIdentifier: app.bundleIdentifier,
          name: app.localizedName ?? "Unknown",
          bundlePath: app.bundleURL?.path,
          isRegularApp: app.activationPolicy == .regular
        )
      }
    )
  }

  /// NSRunningApplication reports a pid of -1 once the app has terminated, so
  /// a sweep catching two apps mid-exit yields two entries under the same key
  /// and traps `Dictionary(uniqueKeysWithValues:)`. Nothing the sampler
  /// reports has a non-positive pid, so a terminated entry could never match a
  /// row: drop it rather than keep unusable metadata.
  static func metadataTable(from entries: [AppMetadata]) -> [Int32: AppMetadata] {
    Dictionary(
      entries.lazy.filter { $0.pid > 0 }.map { ($0.pid, $0) },
      uniquingKeysWith: { first, _ in first }
    )
  }
}

#if DEBUG
  extension MonitorStore {
    /// Same-file access to the private(set) properties above, used only to
    /// build fixture stores for SwiftUI previews and debug tests.
    static func preview(
      cpuGroups: [AppGroup],
      memoryGroups: [AppGroup],
      summary: SystemSummary,
      usesPorcelainAppearance: Bool = true,
      canTerminate: Bool = false,
      portGroups: [PortGroup]? = [],
      gpu: GPUSample? = nil,
      gpuApps: [GPUAppUsage]? = [],
      volumes: [VolumeSnapshot] = [],
      diskActivity: [String: DiskActivity] = [:],
      driveHealth: [DriveHealth] = [],
      canReadDriveHealth: Bool? = nil,
      temperature: TemperatureReading? = nil,
      canReadTemperature: Bool? = nil,
      networkThroughput: NetworkThroughput? = nil,
      power: PowerSnapshot? = nil,
      hasBatteryHardware: Bool? = nil,
      memoryMetric: ProcessMemoryMetric = .physicalFootprint
    ) -> MonitorStore {
      let suiteName = "com.vinnycarpenter.SystemHeadroom.preview.\(UUID().uuidString)"
      guard let defaults = UserDefaults(suiteName: suiteName) else {
        preconditionFailure("Could not create preview defaults")
      }
      defaults.removePersistentDomain(forName: suiteName)
      let store = MonitorStore(
        defaults: defaults,
        capability: canTerminate ? .available : .sandboxed,
        terminator: ProcessTerminator(
          runningApplication: { _ in nil },
          currentStartIdentity: { _ in nil },
          sendSignal: { _, _ in 0 }),
        alertDelivery: NoOpAlertDelivery(),
        driveHealthCapability: (canReadDriveHealth ?? canTerminate) ? .available : .sandboxed,
        temperatureCapability: (canReadTemperature ?? canTerminate) ? .available : .sandboxed,
        hasBatteryHardware: hasBatteryHardware ?? (power != nil))
      store.topCPUGroups = cpuGroups
      store.topMemoryGroups = memoryGroups
      store.portGroups = portGroups
      store.gpu = gpu
      store.topGPUApps = gpuApps
      store.volumes = volumes
      store.diskActivity = diskActivity
      store.driveHealth = driveHealth
      store.temperature = temperature
      store.networkThroughput = networkThroughput
      store.power = power
      store.systemSummary = summary
      store.processMemoryMetric = memoryMetric
      store.lastUpdated = Date()
      store.usesPorcelainAppearance = usesPorcelainAppearance
      return store
    }
  }
#endif
