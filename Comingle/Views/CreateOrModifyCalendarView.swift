//
//  CreateOrModifyCalendarView.swift
//  Comingle
//
//  Created by Terry Yiu on 8/16/24.
//

import Kingfisher
import NostrSDK
import OrderedCollections
import SwiftUI

struct CreateOrModifyCalendarView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: ViewModel

    init(appState: AppState, calendarListEvent: CalendarListEvent? = nil) {
        let viewModel = ViewModel(appState: appState, existingCalendarListEvent: calendarListEvent)
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        if viewModel.canSign && (viewModel.existingCalendarListEvent == nil || viewModel.appState.publicKey?.hex == viewModel.existingCalendarListEvent?.pubkey) {
            Form {
                let title = String(localized: "Title", comment: "Text indicating that the field is for entering a calendar title.")
                Section {
                    TextField(title, text: $viewModel.title)
                } header: {
                    Text(title)
                }

                Section {
                    TextEditor(text: $viewModel.description)
                } header: {
                    Text("Calendar Description", comment: "Section title for calendar description.")
                }

                Section {
                    TextField(String(localized: "https://example.com/image.png", comment: "Example image URL of a calendar event image."), text: $viewModel.imageString)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if let validatedImageURL = viewModel.validatedImageURL {
                        KFImage.url(validatedImageURL)
                            .resizable()
                            .placeholder { ProgressView() }
                            .scaledToFit()
                            .frame(maxWidth: 100, maxHeight: 200)
                    }
                } header: {
                    Text("Image", comment: "Section title for image of the event.")
                }
            }
            .navigationTitle(viewModel.navigationTitle)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: {
                        viewModel.onSaveSuccess = { dismiss() }
                        if viewModel.saveCalendarListEvent() {
                            dismiss()
                        }
                    }, label: {
                        if viewModel.isSaving {
                            ProgressView()
                        } else {
                            Text("Save", comment: "Button to save a form.")
                        }
                    })
                    .disabled(!viewModel.canSave || viewModel.isSaving)
                }
            }
            .alert("Error", isPresented: .constant(viewModel.saveError != nil)) {
                Button("OK") { viewModel.saveError = nil }
            } message: {
                Text(viewModel.saveError ?? "")
            }
        } else {
            // This view should not be used unless the user is signed in with a private key.
            // Therefore, this EmptyView technically should never be shown.
            EmptyView()
        }
    }
}

extension CreateOrModifyCalendarView {
    @Observable class ViewModel: EventCreating {
        let appState: AppState

        let existingCalendarListEvent: CalendarListEvent?

        var title: String = ""
        var description: String = ""
        var imageString: String = ""
        var timeBasedCalendarEventsCoordinates = OrderedSet<EventCoordinates>()

        var isSaving: Bool = false
        var saveError: String?
        var onSaveSuccess: (() -> Void)?

        init(appState: AppState, existingCalendarListEvent: CalendarListEvent?) {
            self.appState = appState
            self.existingCalendarListEvent = existingCalendarListEvent
            reset()
        }

        func reset() {
            title = existingCalendarListEvent?.title ?? ""
            description = existingCalendarListEvent?.content ?? ""
            imageString = existingCalendarListEvent?.imageURL?.absoluteString ?? ""
            timeBasedCalendarEventsCoordinates = OrderedSet(existingCalendarListEvent?.calendarEventCoordinateList ?? [])
        }

        var trimmedTitle: String {
            title.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var trimmedDescription: String {
            description.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var trimmedImageString: String {
            imageString.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var validatedImageURL: URL? {
            guard let url = URL(string: trimmedImageString) else {
                return nil
            }

            return url
        }

        var navigationTitle: String {
            if existingCalendarListEvent != nil {
                String(localized: "Modify Calendar", comment: "Button to modify calendar.")
            } else {
                String(localized: "Create a Calendar", comment: "Navigation title for the view to create a calendar.")
            }
        }

        var canSign: Bool {
            EventSigningService.shared.canSign(appState: appState)
        }

        var canSave: Bool {
            canSign && !trimmedTitle.isEmpty && (trimmedImageString.isEmpty || validatedImageURL != nil)
        }

        func saveCalendarListEvent() -> Bool {
            // Try local signing first
            if let keypair = appState.keypair {
                return saveLocally(keypair: keypair)
            }

            // Try external signing
            if EventSigningService.shared.shouldUseExternalSigner(appState: appState) {
                saveExternally()
                return false
            }

            return false
        }

        private func saveLocally(keypair: Keypair) -> Bool {
            do {
                let event = try calendarListEvent(
                    withIdentifier: existingCalendarListEvent?.identifier ?? UUID().uuidString,
                    title: trimmedTitle,
                    description: trimmedDescription,
                    calendarEventsCoordinates: existingCalendarListEvent?.calendarEventCoordinateList ?? [],
                    imageURL: validatedImageURL,
                    signedBy: keypair
                )
                handleSignedEvent(event)
                return true
            } catch {
                print("Unable to save calendar list event. \(error)")
                return false
            }
        }

        private func saveExternally() {
            guard let unsignedJSON = UnsignedEventBuilder.calendarListEvent(
                identifier: existingCalendarListEvent?.identifier ?? UUID().uuidString,
                title: trimmedTitle,
                description: trimmedDescription.isEmpty ? nil : trimmedDescription,
                imageURL: validatedImageURL
            ) else {
                saveError = "Failed to build calendar event"
                return
            }

            isSaving = true

            ExternalSigner.shared.requestSignEvent(eventJSON: unsignedJSON) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isSaving = false

                    switch result {
                    case .success(let signedEvent):
                        if let event = signedEvent as? CalendarListEvent {
                            self.handleSignedEvent(event)
                            self.onSaveSuccess?()
                        } else {
                            self.saveError = "Invalid signed event type"
                        }
                    case .failure(let error):
                        self.saveError = error.localizedDescription
                    }
                }
            }
        }

        private func handleSignedEvent(_ event: CalendarListEvent) {
            guard let calendarListEventCoordinates = event.replaceableEventCoordinates()?.tag.value else {
                return
            }

            appState.calendarListEvents[calendarListEventCoordinates] = event

            let persistentNostrEvent = PersistentNostrEvent(nostrEvent: event)
            appState.modelContext.insert(persistentNostrEvent)

            do {
                try appState.modelContext.save()
            } catch {
                print("Unable to save to SwiftData. \(error)")
            }

            appState.updateCalendarsTrie(oldCalendar: existingCalendarListEvent, newCalendar: event)
            appState.relayWritePool.publishEvent(event)
        }
    }
}

//#Preview {
//    CreateCalendarView()
//}
