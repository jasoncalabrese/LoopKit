//
//  MockPumpManagerSettingsView.swift
//  MockKitUI
//
//  Created by Nathaniel Hamming on 2023-05-18.
//  Copyright © 2023 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LoopKit
import LoopKitUI
import MockKit

struct MockPumpManagerSettingsView: View {
    fileprivate enum PresentedAlert {
        case resumeInsulinDeliveryError(Error)
        case suspendInsulinDeliveryError(Error)
    }
    
    @Environment(\.dismissAction) private var dismiss
    @Environment(\.guidanceColors) private var guidanceColors
    @Environment(\.insulinTintColor) private var insulinTintColor
    @ObservedObject var viewModel: MockPumpManagerSettingsViewModel
    
    @State private var showSuspendOptions = false
    @State private var presentedAlert: PresentedAlert?

    private var supportedInsulinTypes: [InsulinType]
    private var appName: String
    private let allowDebugFeatures : Bool
    private var title: String
    
    init(pumpManager: MockPumpManager, supportedInsulinTypes: [InsulinType], appName: String, allowDebugFeatures: Bool) {
        viewModel = MockPumpManagerSettingsViewModel(pumpManager: pumpManager)
        title = pumpManager.localizedTitle
        self.supportedInsulinTypes = supportedInsulinTypes
        self.appName = appName
        self.allowDebugFeatures = allowDebugFeatures
    }
    
    var body: some View {
        List {
            statusSection

            followSection

            activitySection
            
            configurationSection
            
            supportSection
        }
        .insetGroupedListStyle()
        .navigationBarItems(trailing: doneButton)
        .navigationBarTitle(Text(title), displayMode: .large)
        .alert(item: $presentedAlert, content: alert(for:))
    }
    
    @ViewBuilder
    /// "Follow Nightscout" (custom)
    @State private var followMessage: String?

    private var followSection: some View {
        Section(footer: Text("Uses the Nightscout remote CGM's site: that Loop's temp basals, boluses, Afrezza and carbs from the last day come to this phone, so IOB, COB and the forecast follow it. Boluses and carbs entered here are added on top, to try what-ifs; Start Over removes them and reloads the followed Loop's. Temp basals come only from the followed Loop; turn off closed loop.")) {
            Toggle("Follow Nightscout", isOn: Binding(
                get: { viewModel.pumpManager.state.followsNightscout },
                set: { isOn in
                    viewModel.pumpManager.state.followsNightscout = isOn
                    if isOn {
                        syncNow()
                    }
                }
            ))
            if viewModel.pumpManager.state.followsNightscout {
                if let status = followMessage ?? viewModel.pumpManager.followStatus {
                    Text(status)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Toggle("Keep Running in Background", isOn: Binding(
                    get: { viewModel.pumpManager.state.keepsRunningWhileFollowing },
                    set: { viewModel.pumpManager.state.keepsRunningWhileFollowing = $0 }
                ))
                Text("Plays silent audio so iOS doesn't pause the app, and the followed Loop's data keeps coming. Uses battery; turn it off to save it.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Toggle("Wake on Dexcom Sensor", isOn: Binding(
                    get: { viewModel.pumpManager.state.wakesOnSensor },
                    set: { viewModel.pumpManager.state.wakesOnSensor = $0 }
                ))
                Text("Wakes Loop each time this phone's Dexcom app connects to its sensor, about every 5 minutes, to read Nightscout. Lighter than silent audio. It only listens, so it never touches a sensor it isn't paired with.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Button("Sync Now", action: syncNow)
                Button("Start Over") {
                    followMessage = "Removing this phone's doses and carbs from the last day, then reloading…"
                    NotificationCenter.default.post(name: NightscoutFollower.startOverNotification, object: viewModel.pumpManager)
                }
                .foregroundColor(.red)
            }
        }
    }

    private func syncNow() {
        followMessage = "Syncing…"
        NotificationCenter.default.post(name: NightscoutFollower.syncNowNotification, object: viewModel.pumpManager)
        viewModel.pumpManager.ensureCurrentPumpData { _ in
            DispatchQueue.main.async {
                followMessage = nil
            }
        }
    }

    private var statusSection: some View {
        Section {
            VStack(spacing: 8) {
                pumpProgressView
                    .openMockPumpSettingsOnLongPress(enabled: true, pumpManager: viewModel.pumpManager, supportedInsulinTypes: supportedInsulinTypes)
                Divider()
                insulinInfo
            }
        }
    }
    
    private var pumpProgressView: some View {
        HStack(alignment: .center, spacing: 16) {
            pumpImage
            expirationArea
                .offset(y: -3)
        }
    }
    
    private var pumpImage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(frameworkColor: "LightGrey")!)
                .frame(width: 77, height: 76)
            Image(frameworkImage: "Pump Simulator")
                .resizable()
                .aspectRatio(contentMode: ContentMode.fit)
                .frame(maxHeight: 70)
                .frame(width: 70)
        }
    }
    
    private var expirationArea: some View {
        VStack(alignment: .leading) {
            expirationText
                .offset(y: 4)
            expirationTime
                .offset(y: 10)
            progressBar
        }
    }
    
    private var expirationText: some View {
        Text("Pump expires in ")
            .font(.subheadline)
            .foregroundColor(.secondary)
    }
    
    private var expirationTime: some View {
        HStack(alignment: .lastTextBaseline) {
            Text("2")
                .font(.system(size: 24, weight: .heavy, design: .default))
            Text("days")
                .font(.system(size: 15, weight: .regular, design: .default))
                .foregroundColor(.secondary)
                .offset(x: -3)
        }
    }
    
    private var progressBar: some View {
        ProgressView(progress: viewModel.pumpExpirationPercentComplete)
            .accentColor(insulinTintColor)
    }
    
    var insulinInfo: some View {
        InsulinStatusView(viewModel: viewModel)
            .environment(\.guidanceColors, guidanceColors)
            .environment(\.insulinTintColor, insulinTintColor)
    }
    
    @ViewBuilder
    private var activitySection: some View {

        if (allowDebugFeatures) {
            settingsSubSection
        }

        suspendResumeInsulinSubSection

        deviceDetailsSubSection

        replaceSystemComponentsSubSection
    }
    
    private var suspendResumeInsulinSubSection: some View {
        Section(header: SectionHeader(label: LocalizedString("Activity", comment: "Section header for the activity section"))) {
            Button(action: suspendResumeTapped) {
                HStack {
                    Image(systemName: "pause.circle.fill")
                        .foregroundColor(viewModel.isDeliverySuspended ? guidanceColors.warning : .accentColor)
                    Text(viewModel.suspendResumeInsulinDeliveryLabel)
                    Spacer()
                    if viewModel.transitioningSuspendResumeInsulinDelivery {
                        ActivityIndicator(isAnimating: .constant(true), style: .medium)
                    }
                }
            }
            .disabled(viewModel.transitioningSuspendResumeInsulinDelivery)
            if viewModel.isDeliverySuspended {
                LabeledValueView(label: LocalizedString("Suspended At", comment: "Label for suspended at field"),
                                 value: viewModel.suspendedAtString)
            }
        }
    }
    
    private func suspendResumeTapped() {
        if viewModel.isDeliverySuspended {
            viewModel.resumeDelivery() { error in
                if let error = error {
                    self.presentedAlert = .resumeInsulinDeliveryError(error)
                }
            }
        } else {
            viewModel.suspendDelivery() { error in
                if let error = error {
                    self.presentedAlert = .suspendInsulinDeliveryError(error)
                }
            }
        }
    }
    
    private var deviceDetailsSubSection: some View {
        Section {
            LabeledValueView(label: "Pump Paired", value: viewModel.lastPumpPairedDateTimeString)
            
            LabeledValueView(label: "Pump Expires", value: viewModel.pumpExpirationDateTimeString)
            
            NavigationLink(destination: DemoPlaceHolderView(appName: appName)) {
                Text("Device Details")
            }
        }
    }
    
    private var replaceSystemComponentsSubSection: some View {
        Section {
            NavigationLink(destination: DemoPlaceHolderView(appName: appName)) {
                Text("Replace Pump")
                    .foregroundColor(.accentColor)
            }
        }
    }

    private var settingsSubSection: some View {
        Section {
            NavigationLink(destination: MockPumpManagerControlsView(pumpManager: viewModel.pumpManager, supportedInsulinTypes: supportedInsulinTypes)) {
                Text("Simulator Settings")
            }
        }
    }

    @ViewBuilder
    private var configurationSection: some View {
        notificationSubSection
        
        pumpTimeSubSection
    }
    
    private var notificationSubSection: some View {
        Section(header: SectionHeader(label: "Configuration")) {
            NavigationLink(destination: DemoPlaceHolderView(appName: appName)) {
                Text("Notification Settings")
            }
        }
    }
    
    private var pumpTimeSubSection: some View {
        Section {
            TimeView(label: "Pump Time")
        }
    }
    
    private var supportSection: some View {
        Section(header: SectionHeader(label: "Support")) {
            NavigationLink(destination: DemoPlaceHolderView(appName: appName)) {
                Text("Get help with your pump")
            }
        }
    }
    
    private var doneButton: some View {
        Button(LocalizedString("Done", comment: "Settings done button label"), action: dismiss)
    }
    
    private func alert(for presentedAlert: PresentedAlert) -> SwiftUI.Alert {
        switch presentedAlert {
        case .suspendInsulinDeliveryError(let error):
            return Alert(
                title: Text("Failed to Suspend Insulin Delivery"),
                message: Text(error.localizedDescription)
            )
        case .resumeInsulinDeliveryError(let error):
            return Alert(
                title: Text("Failed to Resume Insulin Delivery"),
                message: Text(error.localizedDescription)
            )
        }
    }
}

extension MockPumpManagerSettingsView.PresentedAlert: Identifiable {
    var id: Int {
        switch self {
        case .resumeInsulinDeliveryError:
            return 0
        case .suspendInsulinDeliveryError:
            return 1
        }
    }
}

struct MockPumpManagerSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        MockPumpManagerSettingsView(pumpManager: MockPumpManager(), supportedInsulinTypes: [], appName: "Loop", allowDebugFeatures: false)
    }
}
