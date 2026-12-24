import Fritz
import SwiftUI

struct HuggingFaceImportSheet: View {
    let store: ModelsStore

    var body: some View {
        let importer = store.huggingFaceImport
        let transfer = importer.selectedFile.flatMap { store.modelDownloads[$0.id] }
        HuggingFaceImportDialog(
            importer: importer, state: transfer?.state ?? .available,
            isDownloading: transfer?.isDownloading == true, canDownload: !store.modelStorage.isBusy,
            lookup: { input in
                try await store.agent.request("localModels.huggingFaceLookup", params: ["repository": input])
            },
            install: { repository, file in
                _ = store.modelDownloads.transfer(for: file, repository: repository, store: store).install()
            },
            stop: { transfer?.stopDownload() }
        ) {
            ModelStorageDestination(storage: store.modelStorage)
        }
    }
}
