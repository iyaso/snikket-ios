//
// DownloadManager.swift
//
// Siskin IM
// Copyright (C) 2019 "Tigase, Inc." <office@tigase.com>
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program. Look for COPYING file in the top folder.
// If not, see https://www.gnu.org/licenses/.
//

import Foundation
import ImageIO
import MobileCoreServices
import TigaseSwift
import Shared
import UniformTypeIdentifiers

class DownloadManager {
    
    static let instance = DownloadManager();
    static let DOWNLOAD_STATE_CHANGED = Notification.Name("downloadManagerStateChanged");
    
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default;
        config.timeoutIntervalForRequest = 30;
        config.timeoutIntervalForResource = 300;
        return URLSession(configuration: config);
    }();
    
    private let dispatcher = QueueDispatcher(label: "download_manager_queue");
    
    private var inProgress: [URL: Item] = [:];
    
    private var itemDownloadInProgress: [Int] = [];
    
    func downloadInProgress(for url: URL, completionHandler: @escaping (Result<String,DownloadError>)->Void) -> Bool {
        return dispatcher.sync {
            if let item = self.inProgress[url] {
                item.onCompletion(completionHandler);
                return true;
            }
            return false;
        }
    }
    
    func downloadInProgress(for item: ChatAttachment) -> Bool {
        return downloadInProgress(for: item.id);
    }
    
    func downloadInProgress(for id: Int) -> Bool {
        return dispatcher.sync {
            return self.itemDownloadInProgress.contains(id);
        }
    }
    
    private func finishDownloadTracking(id: Int) {
        self.dispatcher.async {
            self.itemDownloadInProgress.removeAll(where: { $0 == id });
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: DownloadManager.DOWNLOAD_STATE_CHANGED,
                    object: nil,
                    userInfo: ["id": id, "inProgress": false]
                );
            }
        }
    }
    
    private func notifyDownloadStarted(id: Int) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: DownloadManager.DOWNLOAD_STATE_CHANGED,
                object: nil,
                userInfo: ["id": id, "inProgress": true]
            );
        }
    }
    
    struct AesGcmParameters: Equatable {
        let httpsURL: URL
        let iv: Data
        let key: Data
    }
    
    /// Parses an XEP-0454 `aesgcm://` URL into its underlying HTTPS URL, IV, and 256-bit (or 128-bit) AES-GCM key.
    static func parseAesGcmURL(_ url: URL) -> AesGcmParameters? {
        guard url.scheme?.lowercased() == "aesgcm",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let fragment = components.fragment,
              !fragment.isEmpty,
              fragment.count % 2 == 0 else {
            return nil;
        }
        
        var rawBytes = Data();
        rawBytes.reserveCapacity(fragment.count / 2);
        var idx = fragment.startIndex;
        while idx < fragment.endIndex {
            let nextIdx = fragment.index(idx, offsetBy: 2);
            guard let hi = fragment[idx].hexDigitValue,
                  let lo = fragment[fragment.index(after: idx)].hexDigitValue else {
                return nil;
            }
            rawBytes.append(UInt8((hi << 4) | lo));
            idx = nextIdx;
        }
        
        // XEP-0454 uses 12-byte IV (or legacy 16-byte IV) + 32-byte AES-256 key (44 or 48 bytes total).
        // Also tolerate 12-byte IV + 16-byte AES-128 key (28 bytes total) if encountered.
        let keyLen: Int
        if rawBytes.count > 32 {
            keyLen = 32
        } else if rawBytes.count == 28 || rawBytes.count == 32 {
            keyLen = 16
        } else {
            return nil
        }
        let ivLen = rawBytes.count - keyLen;
        guard ivLen >= 12 else { return nil; }
        
        let iv = rawBytes.subdata(in: 0..<ivLen);
        let key = rawBytes.subdata(in: ivLen..<rawBytes.count);
        
        components.scheme = "https";
        components.fragment = nil;
        guard let httpsURL = components.url else {
            return nil;
        }
        return AesGcmParameters(httpsURL: httpsURL, iv: iv, key: key);
    }
    
    static func isGenericMimeType(_ mime: String?) -> Bool {
        guard let normalized = mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return true;
        }
        return normalized == "application/octet-stream"
            || normalized == "binary/octet-stream"
            || normalized == "application/binary"
            || normalized == "application/unknown";
    }
    
    static func inferFilename(filename: String?, urlString: String?, localURL: URL? = nil) -> String? {
        if let filename = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !filename.isEmpty {
            return filename;
        }
        if let localName = localURL?.lastPathComponent, !localName.isEmpty, localName != "/" {
            return localName;
        }
        if let urlString, let url = URL(string: urlString) {
            let candidate = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines);
            if !candidate.isEmpty && candidate != "/" {
                return candidate;
            }
        }
        return nil;
    }
    
    static func inferMimeType(mimeType: String?, filename: String?, urlString: String?, localURL: URL? = nil) -> String? {
        if let mimeType, !isGenericMimeType(mimeType) {
            return mimeType;
        }
        if let localURL, let detected = detectMimeTypeFromFile(localURL).mimeType {
            return detected;
        }
        let extCandidates: [String] = [
            localURL?.pathExtension,
            filename.map { URL(fileURLWithPath: $0).pathExtension },
            urlString.flatMap { URL(string: $0)?.pathExtension }
        ].compactMap { ext in
            guard let ext = ext?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !ext.isEmpty else { return nil }
            return ext
        }
        for ext in extCandidates {
            if let utType = UTType(filenameExtension: ext), let preferred = utType.preferredMIMEType, !isGenericMimeType(preferred) {
                return preferred;
            }
        }
        return mimeType;
    }
    
    static func detectMimeTypeFromFile(_ fileURL: URL) -> (mimeType: String?, preferredExtension: String?) {
        // 1. Authoritative image detection via ImageIO (JPEG, PNG, HEIC, WebP, GIF, TIFF, BMP, etc.)
        if let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
           let typeID = CGImageSourceGetType(source) as String?,
           let utType = UTType(typeID) {
            return (utType.preferredMIMEType, utType.preferredFilenameExtension);
        }
        
        // 2. Magic-byte detection for common audio/video/document formats
        if let handle = try? FileHandle(forReadingFrom: fileURL) {
            defer { try? handle.close(); }
            let header = (try? handle.read(upToCount: 16)) ?? Data();
            if header.count >= 4 {
                let bytes = [UInt8](header);
                if bytes.starts(with: [0x25, 0x50, 0x44, 0x46]) { // %PDF
                    return ("application/pdf", "pdf");
                }
                if bytes.starts(with: [0x4F, 0x67, 0x67, 0x53]) { // OggS
                    return ("audio/ogg", "ogg");
                }
                if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { // EBML / WebM / Matroska
                    return ("video/webm", "webm");
                }
                if header.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 { // ....ftyp
                    let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? "";
                    if brand == "M4A " || brand == "M4B " {
                        return ("audio/mp4", "m4a");
                    }
                    if brand == "qt  " {
                        return ("video/quicktime", "mov");
                    }
                    if brand == "heic" || brand == "heix" || brand == "mif1" {
                        return ("image/heic", "heic");
                    }
                    return ("video/mp4", "mp4");
                }
            }
        }
        return (nil, nil);
    }
    
    static func detectMediaMetadata(fileURL: URL, suggestedFilename: String?, serverMimeType: String?, sourceURL: URL?) -> (filename: String, mimeType: String?) {
        let detected = detectMimeTypeFromFile(fileURL);
        var resolvedMime = detected.mimeType;
        if isGenericMimeType(resolvedMime) {
            resolvedMime = inferMimeType(
                mimeType: serverMimeType,
                filename: suggestedFilename,
                urlString: sourceURL?.absoluteString,
                localURL: nil
            );
        }
        
        var baseName = inferFilename(filename: suggestedFilename, urlString: sourceURL?.absoluteString) ?? "file";
        let currentExt = URL(fileURLWithPath: baseName).pathExtension.lowercased();
        let preferredExt = detected.preferredExtension
            ?? resolvedMime.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
            ?? resolvedMime.flatMap { DownloadManager.mimeTypeToExtension(mimeType: $0) };
        
        let genericExtensions: Set<String> = ["", "bin", "dat", "enc", "octet-stream", "tmp", "download"];
        if let preferredExt, !preferredExt.isEmpty, genericExtensions.contains(currentExt) {
            if !currentExt.isEmpty {
                baseName = URL(fileURLWithPath: baseName).deletingPathExtension().lastPathComponent;
            }
            if baseName.isEmpty || baseName == "/" {
                baseName = "file";
            }
            baseName = "\(baseName).\(preferredExt)";
        }
        return (baseName, resolvedMime);
    }
    
    func download(item: ChatAttachment, maxSize: Int64) -> Bool {
        return dispatcher.sync {
            guard let originalUrl = URL(string: item.url) else {
                DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                    appendix.state = .error;
                });
                return false;
            }
            
            guard !itemDownloadInProgress.contains(item.id) else {
                return false;
            }
            
            itemDownloadInProgress.append(item.id);
            notifyDownloadStarted(id: item.id);
            
            if let hash = Digest.sha1.digest(toHex: item.url.data(using: .utf8)!), var params = Settings.sharedDefaults?.dictionary(forKey: "upload-\(hash)"), let filename = params["name"] as? String {
                var jids: [BareJID] = (params["jids"] as? [String])?.map({ BareJID($0) }) ?? [];

                let sharedFileUrl = DBConnection.sharedContainerURL().appendingPathComponent("upload", isDirectory: true).appendingPathComponent(hash, isDirectory: false);

                var handled = false;
                if jids.contains(item.jid) {
                    jids = jids.filter({ (j) -> Bool in
                        return j != item.jid;
                    });
                    params["jids"] = jids.map({ $0.stringValue });
                    
                    _ = DownloadStore.instance.store(sharedFileUrl, filename: filename, with: "\(item.id)");
                    DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                        appendix.filesize = params["size"] as? Int;
                        appendix.mimetype = params["mimeType"] as? String;
                        appendix.filename = filename;
                        appendix.state = .downloaded;
                    });
                    handled = true;
                }
                
                if jids.isEmpty || !FileManager.default.fileExists(atPath: sharedFileUrl.path) {
                    Settings.sharedDefaults?.removeObject(forKey: "upload-\(hash)")
                    if FileManager.default.fileExists(atPath: sharedFileUrl.path) {
                        try? FileManager.default.removeItem(at: sharedFileUrl);
                    }
                } else {
                    Settings.sharedDefaults?.set(params, forKey: "upload-\(hash)");
                }
                guard !handled else {
                    self.itemDownloadInProgress.removeAll(where: { $0 == item.id });
                    self.finishDownloadTracking(id: item.id);
                    return true;
                }
            }
            
            let isAesGcm = originalUrl.scheme?.lowercased() == "aesgcm";
            var url = originalUrl;
            var aesParams: AesGcmParameters? = nil;
            if isAesGcm {
                guard let parsed = DownloadManager.parseAesGcmURL(originalUrl) else {
                    self.itemDownloadInProgress.removeAll(where: { $0 == item.id });
                    self.finishDownloadTracking(id: item.id);
                    DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                        appendix.state = .error;
                    });
                    return false;
                }
                aesParams = parsed;
                url = parsed.httpsURL;
            }
            
            let session = DownloadManager.sharedSession;
            
            let performGetDownload: (String?, String?) -> Void = { headSuggestedFilename, headMimeType in
                DownloadManager.download(session: session, url: url, completionHandler: { result in
                    switch result {
                    case .success((let downloadedUrl, let getFilename)):
                        var finalSourceUrl = downloadedUrl;
                        var dataConsumer: Cipher.TempFileConsumer? = nil;
                        if let aesParams = aesParams {
                            guard let fileSize = try? downloadedUrl.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                                  fileSize >= 16,
                                  let inputStream = InputStream(url: downloadedUrl),
                                  let consumer = Cipher.TempFileConsumer() else {
                                self.finishDownloadTracking(id: item.id);
                                DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                                    appendix.state = .error;
                                });
                                return;
                            }
                            let dataProvider = Cipher.FileDataProvider(inputStream: inputStream, fileSize: fileSize, hasAuthTag: true);
                            let aes = Cipher.AES_GCM();
                            let decryptedOK = aes.decrypt(iv: aesParams.iv, key: aesParams.key, provider: dataProvider, consumer: consumer);
                            consumer.close();
                            guard decryptedOK else {
                                self.finishDownloadTracking(id: item.id);
                                DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                                    appendix.state = .error;
                                });
                                return;
                            }
                            dataConsumer = consumer;
                            finalSourceUrl = consumer.url;
                        }
                        
                        let metadata = DownloadManager.detectMediaMetadata(
                            fileURL: finalSourceUrl,
                            suggestedFilename: headSuggestedFilename ?? getFilename,
                            serverMimeType: headMimeType,
                            sourceURL: url
                        );
                        let storedUrl = DownloadStore.instance.store(finalSourceUrl, filename: metadata.filename, with: "\(item.id)");
                        let actualSize = (try? storedUrl.resourceValues(forKeys: [.fileSizeKey]).fileSize);
                        // Keep dataConsumer alive until after DownloadStore.store has copied it
                        _ = dataConsumer;
                        
                        self.finishDownloadTracking(id: item.id);
                        DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                            appendix.filename = metadata.filename;
                            if let mime = metadata.mimeType {
                                appendix.mimetype = mime;
                            }
                            if let actualSize, actualSize > 0 {
                                appendix.filesize = actualSize;
                            }
                            appendix.state = .downloaded;
                        });
                    case .failure(let err):
                        var statusCode = 0;
                        switch err {
                        case .responseError(let code):
                            statusCode = code;
                        default:
                            break;
                        }
                        self.finishDownloadTracking(id: item.id);
                        DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                            appendix.state = (statusCode == 404 || statusCode == 410) ? .gone : .error;
                        });
                    }
                });
            };
            
            DownloadManager.retrieveHeaders(session: session, url: url, completionHandler: { headersResult in
                switch headersResult {
                case .success(let suggestedFilename, let expectedSize, let mimeType):
                    let isTooBig = expectedSize > 0 && expectedSize > maxSize;
                    let resolvedFilename = DownloadManager.inferFilename(filename: suggestedFilename, urlString: url.absoluteString);
                    let resolvedMime = DownloadManager.inferMimeType(mimeType: mimeType, filename: resolvedFilename, urlString: url.absoluteString);
                    
                    DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                        if expectedSize > 0 {
                            appendix.filesize = Int(expectedSize);
                        }
                        appendix.mimetype = resolvedMime;
                        appendix.filename = resolvedFilename;
                        if isTooBig {
                            appendix.state = .tooBig;
                        }
                    });
                    
                    guard !isTooBig else {
                        self.finishDownloadTracking(id: item.id);
                        return;
                    }
                    
                    performGetDownload(resolvedFilename, resolvedMime);
                case .failure(let statusCode):
                    // Some servers/CDNs reject HEAD with 403/405/501 even though GET works.
                    if statusCode == 405 || statusCode == 501 || statusCode == 403 {
                        performGetDownload(nil, nil);
                        return;
                    }
                    self.finishDownloadTracking(id: item.id);
                    DBChatHistoryStore.instance.updateItem(for: item.account, with: item.jid, id: item.id, updateAppendix: { appendix in
                        appendix.state = (statusCode == 404 || statusCode == 410) ? .gone : .error;
                    });
                }
            })
            return true;
        }
    }
    
    func downloadFile(destination: DownloadStore, as id: String, url: URL, maxSize: Int64, excludedMimetypes: [String], completionHandler: @escaping (Result<String,DownloadError>)->Void) {
        
        dispatcher.async {
            if let item = self.inProgress[url] {
                item.onCompletion(completionHandler);
            } else {
                let item = Item();
                item.onCompletion(completionHandler);
                self.inProgress[url] = item;
                
                self.downloadFile(url: url, maxSize: maxSize, excludedMimetypes: excludedMimetypes) { (result) in
                    self.dispatcher.async {
                        switch result {
                        case .success((let localUrl, let filename)):
                            //let id = UUID().uuidString;
                            _ = destination.store(localUrl, filename: filename, with: id);
                            item.completed(with: .success(id))
                        case .failure(let err):
                            item.completed(with: .failure(err));
                        }
                    }
                }
            }
        }
    }
    
    func downloadFile(url: URL, maxSize: Int64, excludedMimetypes: [String], completionHandler: @escaping (Result<(URL,String),DownloadError>)->Void) {
        let sessionConfig = URLSessionConfiguration.default;
        let session = URLSession(configuration: sessionConfig);
        
        DownloadManager.retrieveHeaders(session: session, url: url, completionHandler: { headersResult in
            switch headersResult {
            case .success(_, _, let mimeType):
                if let type = mimeType {
                    guard !excludedMimetypes.contains(type) else {
                        completionHandler(.failure(.badMimeType(mimeType: type)));
                        return;
                    }
                }
                
                DownloadManager.download(session: session, url: url, completionHandler: completionHandler);
                break;
            case .failure(let statusCode):
                completionHandler(.failure(.responseError(statusCode: statusCode)));
            }
        })
    }
    
    static func download(session: URLSession, url: URL, completionHandler: @escaping (Result<(URL,String), DownloadError>)->Void) {
        let request = URLRequest(url: url);
        let task = session.downloadTask(with: request) { (tempLocalUrl, response, error) in
            if let error = error {
                completionHandler(.failure(.networkError(error: error)));
                return;
            }
            if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                completionHandler(.failure(.responseError(statusCode: httpResponse.statusCode)));
                return;
            }
            if let tempLocalUrl = tempLocalUrl {
                if let filename = response?.suggestedFilename {
                    completionHandler(.success((tempLocalUrl, filename)));
                } else if let mimeType = response?.mimeType, let filenameExt = DownloadManager.mimeTypeToExtension(mimeType: mimeType) {
                    completionHandler(.success((tempLocalUrl, "file.\(filenameExt)")));
                } else if let uti = try? tempLocalUrl.resourceValues(forKeys: [.typeIdentifierKey]).typeIdentifier, let filenameExt = UTTypeCopyPreferredTagWithClass(uti as CFString, kUTTagClassFilenameExtension)?.takeRetainedValue() as String? {
                    completionHandler(.success((tempLocalUrl, "file.\(filenameExt)")));
                } else {
                    completionHandler(.success((tempLocalUrl, tempLocalUrl.lastPathComponent)));
                }
            } else {
                completionHandler(.failure(.responseError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500)));
            }
        }
        task.resume();
    }
    
    static func mimeTypeToExtension(mimeType: String) -> String? {
        let uti = UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, mimeType as CFString, nil)
        guard let fileUTI = uti?.takeRetainedValue(),
            let fileExtension = UTTypeCopyPreferredTagWithClass(fileUTI, kUTTagClassFilenameExtension) else { return nil }

        let extensionString = String(fileExtension.takeRetainedValue())
        return extensionString
    }
    
    static func retrieveHeaders(session: URLSession, url: URL, completionHandler: @escaping (HeadersResult)->Void) {
        var request = URLRequest(url: url);
        request.httpMethod = "HEAD";
        session.dataTask(with: request) { (data, resp, error) in
            guard let response = resp as? HTTPURLResponse else {
                completionHandler(.failure(statusCode: 500));
                return;
            }
            
            switch response.statusCode {
            case 200...299:
                completionHandler(.success(suggestedFilename: response.suggestedFilename, expectedSize: response.expectedContentLength, mimeType: response.mimeType))
            default:
                completionHandler(.failure(statusCode: response.statusCode));
            }
        }.resume();
    }
    
    class Item {
        let operationQueue = OperationQueue();
        var result: Result<String,DownloadError>? = nil;
        
        init() {
            self.operationQueue.isSuspended = true;
        }
        
        func onCompletion(_ completionHandler: @escaping (Result<String,DownloadError>)->Void) {
            operationQueue.addOperation {
                completionHandler(self.result ?? .failure(DownloadError.responseError(statusCode: 500)));
            }
        }
        
        func completed(with result: Result<String,DownloadError>?) {
            self.result = result;
            operationQueue.isSuspended = false;
        }
    }
    
    enum HeadersResult {
        case success(suggestedFilename: String?, expectedSize: Int64, mimeType: String?)
        case failure(statusCode: Int)
    }
        
    enum DownloadError: Error {
        case networkError(error: Error)
        case responseError(statusCode: Int)
        case tooBig(size: Int64, mimeType: String?, filename: String?)
        case badMimeType(mimeType: String?)
    }
}
