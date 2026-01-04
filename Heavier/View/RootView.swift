//
//  ContentView.swift
//  Overload
//
//  Created by Eric Schulte on 9/22/20.
//

import SwiftUI
import CoreData
import Combine
import AppIntents
import StoreKit

struct ContentView: View {
    private static let title = "Exercises"
    
    let viewType: RootView.ViewType

    private var searchHidden: Bool = true
    
    @Environment(\.managedObjectContext) var context
    
    @State var daySelected: DateComponents?
    
    init(viewType: RootView.ViewType) {
        self.viewType = viewType
        searchHidden = viewType == .calendar
    }
    
    var body: some View {
        VStack {
            if viewType == .calendar {
                RootCalendarView(context: context)
            } else {
                ListView()
                    .navigationTitle(ContentView.title)
            }
        }
    }
}

struct RootView: View {

    enum ViewType {
        case list
        case calendar
        
        var icon: Image {
            if self == .calendar {
                return Image(systemName: "calendar")
            } else {
                return Image(systemName: "list.dash")
            }
        }
        
        func toggled() -> ViewType {
            return self == .calendar ? .list : .calendar
        }
        
        mutating func toggle() {
            if self == .calendar {
                self = .list
            } else {
                self = .calendar
            }
        }
    }
    
    @State var viewType: ViewType = .list
    @State var settingsVisible: Bool = false
    @State var announcementsToDisplay: [UserFeatureMessaging.Feature] = []

    @StateObject private var trendsService = WorkoutTrendsService()
    @State private var showTrendsModal: Bool = false
    @State private var trendsModalDate: Date = Date()
    
    func didAcknowledge(feature: UserFeatureMessaging.Feature) {
        announcementsToDisplay.removeAll { found in
            found == feature
        }
    }

    var trendsToolbarItem: AnyView? {
        switch trendsService.state {
        case .loading:
            return AnyView(
                ProgressView()
                    .progressViewStyle(.circular)
            )
        case .dismissed:
            return AnyView(
                Button(action: {
                    // tapped trends button
                    showTrendsModal = true
                }, label: {
                    Image(systemName: "sparkles")
                        .sfDisplay(.bold, size: Theme.Font.Size.large)
                        .foregroundStyle(Color(.liftDateForeground))
                })
            )
        default:
            return nil
        }
    }
    
    @Environment(\.requestReview) var requestReview
    
    var body: some View {
        NavigationView {
            ContentView(viewType: viewType)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: {
                            viewType.toggle()
                        }) {
                            viewType.toggled().icon
                        }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        if let trendsItem = trendsToolbarItem {
                            trendsItem
                        }
                        Button(action: {
                            settingsVisible.toggle()
                        }) {
                            Image(systemName: "gear")
                        }
                    }
                }
        }
        .navigationViewStyle(.stack)
        .accentColor(Color(.accent))
        .edgesIgnoringSafeArea([.top, .bottom])
        .sheet(isPresented: $settingsVisible, content: {
            SettingsView()
        })
        .if(announcementsToDisplay.contains(.siri)) { view in
            view.overlay {
                SiriGuideView(didAcknowledge: didAcknowledge)
            }
        }
        .onAppear {
            let _ = UserFeatureMessaging.shared
            Task {
                await loadTrendsIfNeeded()
            }
        }
        .onReceive(UserFeatureMessaging.shared) { feature in
            announcementsToDisplay.append(feature)
            if feature == .appReview {
                requestReview()
            }
        }
        .onReceive(trendsService.$trends) { markdown in
            // Present the trends modal when the service publishes a non-nil markdown string
            if let md = markdown, !md.isEmpty {
                trendsModalDate = Date()
                showTrendsModal = true
            }
        }
        .sheet(isPresented: $showTrendsModal, onDismiss: {
            // Clear the published trends so we don't automatically re-present
            trendsService.state = .dismissed
        }) {
            WorkoutTrendsView(date: trendsModalDate, trendsText: trendsService.trends!)
        }
    }

    private func loadTrendsIfNeeded() async {
        Task {
            do {
                try await trendsService.fetchTrends()
            } catch {}
        }
    }
}

struct RootView_Previews: PreviewProvider {
    @State static var text = ""
    static var previews: some View {
        Group {
            RootView()
                .previewDisplayName("Light")
            RootView()
                .colorScheme(.dark)
                .previewDisplayName("Dark")
            RootView(viewType: .calendar)
            RootView(viewType: .calendar)
                .environment(\.colorScheme, ColorScheme.dark)
        }.environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
