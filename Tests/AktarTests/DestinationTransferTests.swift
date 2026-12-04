import XCTest

/// The shared test vectors (made with Node's WebCrypto) that the Windows
/// and mobile apps check too, so all of them read each other's links.
final class DestinationTransferTests: XCTestCase {
    private let code = "K7P2-QX9M-4TRW"
    private let fullURL = "aktar://import#AQABAgMEBQYHCAkKCwwNDg-goaKjpKWmp6ipqqtb3kuNh7HmTZAAsoxnF4uSJvWbwAcgdjc8HykCZWgeykwGbFBmIzNl1Q3viSEVqd1NN5aRoH7z0vbPMhXSMtczXgNXHOZ76srLl2yVJFMp5QJQGdIkCtC5G7UPaOVIAKIqQ5npKkPWys4iGdM3lyb5puIHiV-LTGQlCm02n9N14hgmLpJGW1m2lVFisMr3qI03gEcxYSQ4ESH5OuyV2nHLx-IyxauI9iUhCEHUMZSXsJwsf3cNt8WzDgjVuNJOUmdKqD5I9k2Tw5hpHzqzxwxGJARrI0R9T8ZqSRkWWVl7LOY0tVK17CRjT_uU_c4gYZ6UVxxmYMDdVQSv5d4dFz2Otic8pfGW0jNiGSwCMTR5h8rHCn07FCNKpK_mziP0-CfUSrsdobas_LGisvfm69M3loMmmX6USbCzjLm0S0ua9AmKSank57zEvmRk2p-3BWG3LT6W0gOCa6_1MqQfwBKYMhqK2E3r-3BSV5LwjcznsOPY42_8BkPDfsacI-06LYa7ecKWkPdlIEwx7WE-HnS2TA-tfNSvxevlf6vPOA_YRECyQ1A2OHoQHj7vTAhCtsBt9QhzKCytGb3qV7uZZH1OxSwXBEeu03_MlEjbexFL_2ebcnhlgT7fu_iIpjkWchk35aNl9VjtW8wd3b9i75x-SHhX7C-_lGqjuulZFMVfLXxcFyrL2hKvag5O8kvtJ1xANK22lAK1uoFYIswA5JxXXyIppkcQo5l2PdKJCrzYToVbBRXH6FHYzVWPc3txe3wv9-2fZxZ23LRtzoUTgwoM-sdCxR2xuO-qXyREli016h8jeZMg7dGGjIV3LhSA2q1a1042lrGK25LKBuypulofHAD_3M9pqeL3yBxd9-7HvoC4qeFMbnuX_kDEQ96vnfD7YfR8fakpFLrB_5rKwvUwqXDjk-4dGN_YnFtWVmmKnDpnYrmD3SMLEwCvjun68bE6xlWak2TOWYEoAKeKxBy2PJjUrbL8cqnYpw12"
    private let minimalURL = "aktar://import#AQABAgMEBQYHCAkKCwwNDg-goaKjpKWmp6ipqqtb3kuNh7HmTZAAsoxnF4uSJvWbwAcgdjc8HykCY2sexEkIGCNmWERsoA2f-1YQqaZAM-KR1X_z2vLMQxulRNBFXgNXHOZ76srLl3KfOH8DqV0aBtQyW5nvSf1IdulSa9cqDNfjMUPAycY-CKM_l2Kvs_FeyQXUAR9PGWEsgdNp4BwpIZVOUhr41EdisZOp9Jw5lwR1dHg4ADawbqib1DHbyu0n3uDcoHJrRkbBIZfGppFzOiRT7ZLEWUyI1OFgEzkNpnoNtESI2Z9nFS3jk1cMcEx0YUxqHJo1EwgAWVdoLeZi9gK76SsoT-CpvpZqR56eTh9pNp_dDlOg_4lYUSLVrikhpa6O3GJsGSoSdkg6g9f2Em00M2ADtYjB5y3stTrUTr4a1vbn__r09ean6d4l2d9olT2WQbjB0vS4TFKM_hO9Cuf3kb_GvGVk2tivHSupPTjVjFzcZaP2NaQOnwfbdxLPnkOq7XBsVpun04vHtvTX4h2nQ1a8KNyCI6tlJZO-a8vJkKJrdl0n-kkiCVrxD2SkP5zmzO38eOaCfgfJWgvsGGcyIntXUEy8A09FoOZ441goeDiIHrruFOXHOyNclHP2dLtVPlMGzKCIDra0JXr1"
    private let newerVersionURL = "aktar://import#AgABAgMEBQYHCAkKCwwNDg-goaKjpKWmp6ipqqtb3kuNh7HmTZAAsoxnF4uSJvWbwAcgdjc8HykCZWgeykwGbFBmIzNl1Q3viSEVqd1NN5aRoH7z0vbPMhXSMtczXgNXHOZ76srLl2yVJFMp5QJQGdIkCtC5G7UPaOVIAKIqQ5npKkPWys4iGdM3lyb5puIHiV-LTGQlCm02n9N14hgmLpJGW1m2lVFisMr3qI03gEcxYSQ4ESH5OuyV2nHLx-IyxauI9iUhCEHUMZSXsJwsf3cNt8WzDgjVuNJOUmdKqD5I9k2Tw5hpHzqzxwxGJARrI0R9T8ZqSRkWWVl7LOY0tVK17CRjT_uU_c4gYZ6UVxxmYMDdVQSv5d4dFz2Otic8pfGW0jNiGSwCMTR5h8rHCn07FCNKpK_mziP0-CfUSrsdobas_LGisvfm69M3loMmmX6USbCzjLm0S0ua9AmKSank57zEvmRk2p-3BWG3LT6W0gOCa6_1MqQfwBKYMhqK2E3r-3BSV5LwjcznsOPY42_8BkPDfsacI-06LYa7ecKWkPdlIEwx7WE-HnS2TA-tfNSvxevlf6vPOA_YRECyQ1A2OHoQHj7vTAhCtsBt9QhzKCytGb3qV7uZZH1OxSwXBEeu03_MlEjbexFL_2ebcnhlgT7fu_iIpjkWchk35aNl9VjtW8wd3b9i75x-SHhX7C-_lGqjuulZFMVfLXxcFyrL2hKvag5O8kvtJ1xANK22lAK1uoFYIswA5JxXXyIppkcQo5l2PdKJCrzYToVbBRXH6FHYzVWPc3txe3wv9-2fZxZ23LRtzoUTgwoM-sdCxR2xuO-qXyREli016h8jeZMg7dGGjIV3LhSA2q1a1042lrGK25LKBuypulofHAD_3M9pqeL3yBxd9-7HvoC4qeFMbnuX_kDEQ96vnfD7YfR8fakpFLrB_5rKwvUwqXDjk-4dGN_YnFtWVmmKnDpnYrmD3SMLEwCvjun68bE6xlWak2TOWYEoAKeKxBy2PJjUrbL8cqnYpw12"
    private let newerPayloadURL = "aktar://import#AQABAgMEBQYHCAkKCwwNDg-goaKjpKWmp6ipqqtb3kuNh7LmTZAAsoxnF4uSJvWbwAcgdjc8HykCZWgeykwGbFBmIzNl1Q3viSEVqd1NN5aRoH7z0vbPMhXSMtczXgNXHOZ76srLl2yVJFMp5QJQGdIkCtC5G7UPaOVIAKIqQ5npKkPWys4iGdM3lyb5puIHiV-LTGQlCm02n9N14hgmLpJGW1m2lVFisMr3qI03gEcxYSQ4ESH5OuyV2nHLx-IyxauI9iUhCEHUMZSXsJwsf3cNt8WzDgjVuNJOUmdKqD5I9k2Tw5hpHzqzxwxGJARrI0R9T8ZqSRkWWVl7LOY0tVK17CRjT_uU_c4gYZ6UVxxmYMDdVQSv5d4dFz2Otic8pfGW0jNiGSwCMTR5h8rHCn07FCNKpK_mziP0-CfUSrsdobas_LGisvfm69M3loMmmX6USbCzjLm0S0ua9AmKSank57zEvmRk2p-3BWG3LT6W0gOCa6_1MqQfwBKYMhqK2E3r-3BSV5LwjcznsOPY42_8BkPDfsacI-06LYa7ecKWkPdlIEwx7WE-HnS2TA-tfNSvxevlf6vPOA_YRECyQ1A2OHoQHj7vTAhCtsBt9QhzKCytGb3qV7uZZH1OxSwXBEeu03_MlEjbexFL_2ebcnhlgT7fu_iIpjkWchk35aNl9VjtW8wd3b9i75x-SHhX7C-_lGqjuulZFMVfLXxcFyrL2hKvag5O8kvtJ1xANK22lAK1uoFYIswA5JxXXyIppkcQo5l2PdKJCrzYToVbBRXH6FHYzVWPc3txe3wv9-2fZxZ23LRtzoUTgwoM-sdCxR2xuO-qXyREli016h8jeZMg7dGGjIV3LhSA2q1a1042lrGK25LKBuypulofHAD_3M9pqeL3yBxd9-7HvoC4qeFMbnuX_kDEQ96vnfD7YfR8fakpFLrB_5rKwvUwqXDjk-4dGN_YnFtWVmmKnDpnYrmD3SMLEwCvjun68bE6xlWak2TOWYEoAKfyYzVVEwpjS1uRXX1MUQGF"

    func testFullVector() throws {
        let payload = try DestinationTransfer.open(fullURL, code: code)
        let destination = payload.destination
        XCTAssertEqual(destination.id, UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        XCTAssertEqual(destination.name, "Screenshots")
        XCTAssertEqual(destination.preset, .cloudflareR2)
        XCTAssertEqual(destination.accountID, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(destination.endpoint, "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com")
        XCTAssertEqual(destination.region, "auto")
        XCTAssertEqual(destination.bucket, "shots")
        XCTAssertEqual(destination.publicBaseURL, "https://files.example.com")
        XCTAssertEqual(destination.objectPathTemplate, "{year}/{month}/{uuid}.{ext}")
        XCTAssertFalse(destination.forcePathStyle)
        XCTAssertFalse(destination.isDefault)
        XCTAssertEqual(destination.outputMode, .markdown)
        XCTAssertEqual(destination.expiryDays, 30)
        XCTAssertEqual(destination.temporaryLink, .hour)
        XCTAssertEqual(destination.imageMetadata, .removeAll)
        XCTAssertEqual(destination.folderUpload, .keepStructure)
        XCTAssertEqual(destination.imageProcessing, ImageProcessing(format: .webp, quality: 80, maxLongEdge: 2560))
        XCTAssertEqual(payload.credentials.accessKeyId, "EXAMPLEACCESSKEYID000")
        XCTAssertEqual(payload.credentials.secretAccessKey, "example-secret-not-real-0000000000000000")
        XCTAssertNil(payload.credentials.sessionToken)
        XCTAssertEqual(payload.customTemplate, "![{filename}]({url})")
    }

    func testMinimalVectorIsReadLeniently() throws {
        let payload = try DestinationTransfer.open(minimalURL, code: "k7p2 qx9m 4trw")
        let destination = payload.destination
        XCTAssertEqual(destination.id, UUID(uuidString: "0E984725-C51C-4BF4-9960-E1C80E27ABA0"))
        XCTAssertEqual(destination.name, "MinIO")
        XCTAssertEqual(destination.preset, .minIO)
        XCTAssertNil(destination.accountID)
        XCTAssertEqual(destination.endpoint, "http://192.168.1.10:9000")
        XCTAssertEqual(destination.region, "us-east-1")
        XCTAssertEqual(destination.publicBaseURL, "http://192.168.1.10:9000/uploads")
        XCTAssertEqual(destination.objectPathTemplate, "{uuid}.{ext}")
        XCTAssertTrue(destination.forcePathStyle)
        // "bogus" isn't an output mode, and "heic" isn't a format, which
        // drops the whole image processing setting.
        XCTAssertNil(destination.outputMode)
        XCTAssertNil(destination.imageProcessing)
        XCTAssertNil(destination.expiryDays)
        XCTAssertNil(destination.temporaryLink)
        XCTAssertNil(destination.imageMetadata)
        XCTAssertNil(destination.folderUpload)
        XCTAssertEqual(payload.credentials.accessKeyId, "minioadmin")
        XCTAssertEqual(payload.credentials.secretAccessKey, "minioadmin")
        XCTAssertNil(payload.customTemplate)
    }

    func testWrongCode() {
        XCTAssertThrowsError(try DestinationTransfer.open(fullURL, code: "K7P2QX9M4TRX")) { error in
            XCTAssertEqual(error as? DestinationTransferError, .wrongCode)
        }
        // Not a code at all: not even tried.
        XCTAssertThrowsError(try DestinationTransfer.open(fullURL, code: "K7P2-QX9M")) { error in
            XCTAssertEqual(error as? DestinationTransferError, .wrongCode)
        }
    }

    /// The shared vectors with a 2 (in the envelope, and in `v`) were
    /// "newer" until version 2 came for WebDAV (docs/storage-backends.md).
    /// A receiver that knows version 2 reads S3 destinations in it too.
    func testVersion2VectorsAreRead() throws {
        for url in [newerVersionURL, newerPayloadURL] {
            let payload = try DestinationTransfer.open(url, code: code)
            XCTAssertEqual(payload.destination.name, "Screenshots")
            XCTAssertEqual(payload.destination.preset, .cloudflareR2)
        }
        XCTAssertNoThrow(try DestinationTransfer.envelope(from: newerVersionURL))
    }

    func testNewerVersion() throws {
        let plaintext = try DestinationTransfer.encodePayload(.init(destination: Self.webdavDestination, credentials: Self.webdavCredentials, customTemplate: nil))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        root["v"] = 3
        let newerJSON = try JSONSerialization.data(withJSONObject: root)
        let salt = Data(repeating: 1, count: 16)
        let nonce = Data(repeating: 2, count: 12)
        let newerEnvelope = try DestinationTransfer.seal(plaintext: plaintext, code: sealCode, salt: salt, nonce: nonce, version: 3)
        let newerPayload = try DestinationTransfer.seal(plaintext: newerJSON, code: sealCode, salt: salt, nonce: nonce, version: 2)
        for url in [newerEnvelope, newerPayload] {
            XCTAssertThrowsError(try DestinationTransfer.open(url, code: code)) { error in
                XCTAssertEqual(error as? DestinationTransferError, .newerVersion)
            }
        }
        // Turned away before a code is asked for.
        XCTAssertThrowsError(try DestinationTransfer.envelope(from: newerEnvelope)) { error in
            XCTAssertEqual(error as? DestinationTransferError, .newerVersion)
        }
    }

    func testWebDAVTravelsAsVersion2() throws {
        let link = try DestinationTransfer.seal(.init(destination: Self.webdavDestination, credentials: Self.webdavCredentials, customTemplate: nil), code: sealCode)
        let envelope = try DestinationTransfer.envelope(from: link)
        XCTAssertEqual(envelope.first, 2)
        let plaintext = try DestinationTransfer.encodePayload(.init(destination: Self.webdavDestination, credentials: Self.webdavCredentials, customTemplate: nil))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual(root["v"] as? Int, 2)
        let sent = try XCTUnwrap(root["destination"] as? [String: Any])
        XCTAssertEqual(sent["preset"] as? String, "webdav")
        XCTAssertEqual(sent["bucket"] as? String, "")
        XCTAssertEqual(sent["region"] as? String, "")

        let payload = try DestinationTransfer.open(link, code: code)
        var expected = Self.webdavDestination
        expected.isDefault = false
        XCTAssertEqual(payload.destination, expected)
        XCTAssertEqual(payload.destination.kind, .webdav)
        XCTAssertEqual(payload.credentials.accessKeyId, "me")
        XCTAssertEqual(payload.credentials.secretAccessKey, "app-password")
    }

    func testS3StaysVersion1() throws {
        let s3 = try DestinationTransfer.open(fullURL, code: code)
        let link = try DestinationTransfer.seal(s3, code: sealCode)
        XCTAssertEqual(try DestinationTransfer.envelope(from: link).first, 1)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: DestinationTransfer.encodePayload(s3)) as? [String: Any])
        XCTAssertEqual(root["v"] as? Int, 1)
    }

    /// Only S3 needs a bucket: a WebDAV destination comes with an empty one,
    /// or none.
    func testWebDAVNeedsNoBucket() throws {
        for bucket in ["", nil] as [String?] {
            var destination: [String: Any] = ["id": "0e984725-c51c-4bf4-9960-e1c80e27aba0", "name": "A", "preset": "webdav", "endpoint": "https://dav.example.com/files", "publicBaseURL": "https://files.example.com"]
            destination["bucket"] = bucket
            let object: [String: Any] = ["v": 2, "destination": destination, "credentials": ["accessKeyId": "a", "secretAccessKey": "s"]]
            let payload = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(payload.destination.bucket, "")
            XCTAssertEqual(payload.destination.region, "")
            XCTAssertFalse(payload.destination.forcePathStyle)
        }
    }

    /// `seal` takes the code as `generateCode` makes it, without hyphens.
    private var sealCode: String { DestinationTransfer.normalizeCode(code)! }

    private static let webdavDestination = DestinationConfig(
        id: UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!,
        name: "Nextcloud",
        preset: .webdav,
        accountID: nil,
        endpoint: "https://cloud.example.com/remote.php/dav/files/me/aktar",
        region: "",
        bucket: "",
        publicBaseURL: "https://files.example.com/aktar",
        objectPathTemplate: "{year}/{short}.{ext}",
        forcePathStyle: false,
        isDefault: true,
        shortCache: true,
        sharePage: true
    )

    private static let webdavCredentials = StorageCredentials(accessKeyId: "me", secretAccessKey: "app-password", sessionToken: nil)

    func testNotAktarTransfer() {
        var inputs = ["https://example.com", "aktar://import#", "aktar://import#AAAA", "hello"]
        // A version byte of 0, at full length.
        inputs.append(DestinationTransfer.linkPrefix + DestinationTransfer.base64URLEncoded(Data(count: 64)))
        for input in inputs {
            XCTAssertThrowsError(try DestinationTransfer.envelope(from: input), input) { error in
                XCTAssertEqual(error as? DestinationTransferError, .notAktarTransfer, input)
            }
        }
    }

    func testAcceptedLinkForms() throws {
        let encoded = String(fullURL.dropFirst(DestinationTransfer.linkPrefix.count))
        for input in ["  \(fullURL)\n", "AKTAR://Import#\(encoded)", encoded] {
            XCTAssertNoThrow(try DestinationTransfer.envelope(from: input), input)
        }
        XCTAssertEqual(try DestinationTransfer.open(encoded, code: code).destination.name, "Screenshots")
    }

    func testCodeNormalization() {
        let cases: [String: String?] = [
            "k7p2 qx9m 4trw": "K7P2QX9M4TRW",
            "K7P2-QX9M-4TRW": "K7P2QX9M4TRW",
            "OIL0-0111-11AB": "0110011111AB",
            "K7P2-QX9M": nil,
            "K7P2-QX9M-4TRWX": nil,
            "K7P2-QX9M-4TRU": nil,
        ]
        for (input, expected) in cases {
            XCTAssertEqual(DestinationTransfer.normalizeCode(input), expected, input)
        }
    }

    func testGeneratedCodes() {
        for _ in 0..<50 {
            let code = DestinationTransfer.generateCode()
            XCTAssertEqual(code.count, 12)
            XCTAssertEqual(DestinationTransfer.normalizeCode(code), code)
            XCTAssertEqual(DestinationTransfer.displayCode(code).count, 14)
        }
        XCTAssertEqual(DestinationTransfer.displayCode("K7P2QX9M4TRW"), "K7P2-QX9M-4TRW")
    }

    func testCodeInputFormatting() {
        let cases = [
            "": "",
            "k": "K",
            "k7p2": "K7P2",
            "k7p2q": "K7P2-Q",
            "K7P2-QX9M-4TRW": "K7P2-QX9M-4TRW",
            "k7p2 qx9m 4trw": "K7P2-QX9M-4TRW",
            " K7P2QX9M4TRW\n": "K7P2-QX9M-4TRW",
            "K7P2-QX9M-4TRW-XYZ": "K7P2-QX9M-4TRW",
            "K7P2-": "K7P2",
            "oil0": "OIL0",
            "ç!K7_é": "K7",
        ]
        for (input, expected) in cases {
            XCTAssertEqual(DestinationTransfer.formatCodeInput(input), expected, input)
        }
    }

    func testCodeInputEditing() {
        func edit(_ proposed: String, _ caret: Int, from original: String, _ originalCaret: Int) -> String {
            let result = DestinationTransfer.editCodeInput(proposed: proposed, caret: caret, original: original, originalCaret: originalCaret)
            var text = result.text
            text.insert("|", at: text.index(text.startIndex, offsetBy: result.caret))
            return text
        }
        // Typing at the end adds the hyphen and keeps the caret last.
        XCTAssertEqual(edit("K7P2Q", 5, from: "K7P2", 4), "K7P2-Q|")
        XCTAssertEqual(edit("k7p2-qx9m4", 10, from: "K7P2-QX9M", 9), "K7P2-QX9M-4|")
        // A typed hyphen changes nothing.
        XCTAssertEqual(edit("K7P2-", 5, from: "K7P2", 4), "K7P2|")
        // Typing in the middle keeps the caret after the new character.
        XCTAssertEqual(edit("K7AP2-QX9M", 3, from: "K7P2-QX9M", 2), "K7A|P-2QX9-M")
        XCTAssertEqual(edit("K7P2X-QX9M", 5, from: "K7P2-QX9M", 4), "K7P2-X|QX9-M")
        // Backspace removes the last character, and the hyphen before it.
        XCTAssertEqual(edit("K7P2-", 5, from: "K7P2-Q", 6), "K7P2|")
        // Backspace right after a hyphen removes the character before it.
        XCTAssertEqual(edit("K7P2QX9M", 4, from: "K7P2-QX9M", 5), "K7P|Q-X9M")
        // Forward delete right before a hyphen removes the character after it.
        XCTAssertEqual(edit("K7P2QX9M", 4, from: "K7P2-QX9M", 4), "K7P2|-X9M")
        // Deleting a selection that was only the hyphen changes nothing.
        XCTAssertEqual(edit("K7P2QX9M", 4, from: "K7P2-QX9M", -1), "K7P2|-QX9M")
        // Backspace in the middle.
        XCTAssertEqual(edit("K7P-QX9M", 3, from: "K7P2-QX9M", 4), "K7P|Q-X9M")
        // Pasting a whole code, with or without separators.
        XCTAssertEqual(edit("k7p2 qx9m 4trw", 14, from: "", 0), "K7P2-QX9M-4TRW|")
        XCTAssertEqual(edit("K7P2QX9M4TRW", 12, from: "", 0), "K7P2-QX9M-4TRW|")
        XCTAssertEqual(edit("K7P2-QX9M-4TRW", 14, from: "", 0), "K7P2-QX9M-4TRW|")
        // Past 12 characters the rest is dropped.
        XCTAssertEqual(edit("K7P2-QX9M-4TRWZ", 15, from: "K7P2-QX9M-4TRW", 14), "K7P2-QX9M-4TRW|")
        XCTAssertEqual(edit("ZK7P2-QX9M-4TRW", 1, from: "K7P2-QX9M-4TRW", 0), "Z|K7P-2QX9-M4TR")
        // What it formats to still decodes as the code.
        XCTAssertEqual(DestinationTransfer.normalizeCode(DestinationTransfer.formatCodeInput("k7p2qx9m4trw")), "K7P2QX9M4TRW")
    }

    func testUploadsToSamePlace() throws {
        let existing = try DestinationTransfer.open(fullURL, code: code).destination
        var imported = existing
        imported.endpoint = "  0123456789ABCDEF0123456789abcdef.R2.cloudflarestorage.com/ "
        imported.bucket = " shots\n"
        imported.name = "Renamed"
        XCTAssertTrue(DestinationTransfer.uploadsToSamePlace(imported, as: existing))

        imported.bucket = "other"
        XCTAssertFalse(DestinationTransfer.uploadsToSamePlace(imported, as: existing))
        imported.bucket = "Shots"
        XCTAssertFalse(DestinationTransfer.uploadsToSamePlace(imported, as: existing))
        imported = existing
        imported.endpoint = "https://attacker.example.com"
        XCTAssertFalse(DestinationTransfer.uploadsToSamePlace(imported, as: existing))
        imported.endpoint = "http://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com"
        XCTAssertFalse(DestinationTransfer.uploadsToSamePlace(imported, as: existing))
    }

    func testRoundTrip() throws {
        let destination = DestinationConfig(
            id: UUID(),
            name: "Builds",
            preset: .amazonS3,
            accountID: nil,
            endpoint: "https://s3.eu-west-1.amazonaws.com",
            region: "eu-west-1",
            bucket: "builds",
            publicBaseURL: "https://builds.example.com",
            objectPathTemplate: "{filename}",
            forcePathStyle: true,
            isDefault: true,
            outputMode: .custom,
            expiryDays: 7,
            temporaryLink: .day,
            imageMetadata: .keepAll,
            folderUpload: .zip,
            imageProcessing: ImageProcessing(format: .avif, quality: nil, maxLongEdge: 1280),
            thumbnails: .bucket,
            thumbnailPrefix: "previews/",
            useFor: FileRouting(kinds: [.image, .video], extensions: ["dmg"]),
            shortCache: true,
            cloudflareZoneId: "abc123",
            hooks: [WatchHook(kind: .webhook, target: "https://example.com/hook"), WatchHook(kind: .script, target: "notify.sh", enabled: false)],
            trash: false
        )
        let credentials = StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: "session", cloudflareToken: "cf")
        let code = DestinationTransfer.generateCode()
        let link = try DestinationTransfer.seal(.init(destination: destination, credentials: credentials, customTemplate: "<{url}>"), code: code)
        XCTAssertTrue(link.hasPrefix(DestinationTransfer.linkPrefix))
        XCTAssertFalse(link.contains(code))

        let payload = try DestinationTransfer.open(link, code: DestinationTransfer.displayCode(code).lowercased())
        var expected = destination
        // Never sent: the receiving device has its own default.
        expected.isDefault = false
        // Hooks get new IDs on the receiving device.
        expected.hooks = payload.destination.hooks.map { received in
            zip(received, destination.hooks ?? []).map { new, old in
                var hook = old
                hook.id = new.id
                return hook
            }
        }
        XCTAssertEqual(payload.destination, expected)
        XCTAssertEqual(payload.credentials.cloudflareToken, "cf")
        XCTAssertEqual(payload.credentials.accessKeyId, "id")
        XCTAssertEqual(payload.credentials.secretAccessKey, "secret")
        XCTAssertEqual(payload.credentials.sessionToken, "session")
        XCTAssertEqual(payload.customTemplate, "<{url}>")

        // Every share is encrypted afresh.
        let again = try DestinationTransfer.seal(.init(destination: destination, credentials: credentials, customTemplate: nil), code: code)
        XCTAssertNotEqual(again, link)
    }

    func testShortLinksTravel() throws {
        var destination = try DestinationTransfer.open(fullURL, code: code).destination
        var custom = ShortLinkProviders.customTemplate
        custom.create.path = "https://api.example.com/shorten"
        destination.shortLinks = ShortLinkSettings(providerId: "custom", custom: custom, onlyLongerThan: 30, allowInsecureHTTP: true)
        let credentials = StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: nil, shortLinkToken: "short-secret")
        let plaintext = try DestinationTransfer.encodePayload(.init(destination: destination, credentials: credentials, customTemplate: nil))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual((root["credentials"] as? [String: Any])?["shortLinkToken"] as? String, "short-secret")
        let sent = try XCTUnwrap((root["destination"] as? [String: Any])?["shortLinks"] as? [String: Any])
        XCTAssertEqual(sent["providerId"] as? String, "custom")
        XCTAssertEqual(sent["onlyLongerThan"] as? Int, 30)
        // The token is never in the settings.
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: sent), as: UTF8.self).contains("short-secret"))

        let payload = try DestinationTransfer.decodePayload(plaintext)
        XCTAssertEqual(payload.destination.shortLinks, destination.shortLinks)
        XCTAssertEqual(payload.credentials.shortLinkToken, "short-secret")

        // A provider this app doesn't know leaves short links off, and its
        // token isn't kept; the rest of the destination imports.
        var unknown = root
        var object = try XCTUnwrap(root["destination"] as? [String: Any])
        object["shortLinks"] = ["providerId": "bitly-next", "onlyLongerThan": "x"]
        unknown["destination"] = object
        let lenient = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: unknown))
        XCTAssertNil(lenient.destination.shortLinks)
        XCTAssertNil(lenient.credentials.shortLinkToken)
        XCTAssertEqual(lenient.destination.name, destination.name)

        // No short links: neither field is sent.
        destination.shortLinks = nil
        let without = try XCTUnwrap(JSONSerialization.jsonObject(with: DestinationTransfer.encodePayload(.init(destination: destination, credentials: credentials, customTemplate: nil))) as? [String: Any])
        XCTAssertNil((without["destination"] as? [String: Any])?["shortLinks"])
        XCTAssertNil((without["credentials"] as? [String: Any])?["shortLinkToken"])
    }

    func testCustomTemplateOnlySentForCustomOutput() throws {
        let destination = try DestinationTransfer.open(fullURL, code: code).destination
        let credentials = StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: nil)
        let data = try DestinationTransfer.encodePayload(.init(destination: destination, credentials: credentials, customTemplate: "x"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["customTemplate"])
        let sent = try XCTUnwrap(json["destination"] as? [String: Any])
        XCTAssertNil(sent["isDefault"])
        XCTAssertNil((json["credentials"] as? [String: Any])?["sessionToken"])
    }

    func testMissingRequiredFields() {
        let valid: [String: Any] = [
            "v": 1,
            "destination": ["id": "0e984725-c51c-4bf4-9960-e1c80e27aba0", "name": "A", "preset": "customS3", "endpoint": "e", "bucket": "b", "publicBaseURL": "p"],
            "credentials": ["accessKeyId": "a", "secretAccessKey": "s"],
        ]
        func decode(_ object: [String: Any]) throws -> DestinationTransfer.Payload {
            try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: object))
        }
        let payload = try? decode(valid)
        XCTAssertEqual(payload?.destination.id.uuidString, "0E984725-C51C-4BF4-9960-E1C80E27ABA0")
        XCTAssertEqual(payload?.destination.region, ProviderPreset.customS3.defaultRegion)
        XCTAssertEqual(payload?.destination.objectPathTemplate, "{year}/{month}/{uuid}.{ext}")
        XCTAssertEqual(payload?.destination.forcePathStyle, false)

        for key in ["id", "name", "preset", "endpoint", "bucket", "publicBaseURL"] {
            var destination = valid["destination"] as! [String: Any]
            destination[key] = nil
            var broken = valid
            broken["destination"] = destination
            XCTAssertThrowsError(try decode(broken), key)
            destination[key] = key == "id" ? "not-a-uuid" : ""
            broken["destination"] = destination
            XCTAssertThrowsError(try decode(broken), key)
        }
        var noSecret = valid
        noSecret["credentials"] = ["accessKeyId": "a"]
        XCTAssertThrowsError(try decode(noSecret))

        var wrongTypes = valid
        var destination = valid["destination"] as! [String: Any]
        destination["temporaryLink"] = 1234
        destination["expiryDays"] = 2
        destination["forcePathStyle"] = 1
        destination["imageProcessing"] = ["format": "webp", "quality": "80", "maxLongEdge": 999]
        wrongTypes["destination"] = destination
        let lenient = try? decode(wrongTypes)
        XCTAssertNotNil(lenient)
        XCTAssertNil(lenient?.destination.temporaryLink)
        XCTAssertNil(lenient?.destination.expiryDays)
        XCTAssertEqual(lenient?.destination.forcePathStyle, false)
        XCTAssertEqual(lenient?.destination.imageProcessing, ImageProcessing(format: .webp))
    }

    func testThumbnailFieldsAreLenient() throws {
        func decoded(_ thumbnails: Any, _ prefix: Any) throws -> DestinationConfig {
            let json: [String: Any] = [
                "v": 1,
                "destination": [
                    "id": UUID().uuidString, "name": "A", "preset": "customS3", "endpoint": "https://s3.example.com",
                    "bucket": "b", "publicBaseURL": "https://files.example.com",
                    "thumbnails": thumbnails, "thumbnailPrefix": prefix,
                ],
                "credentials": ["accessKeyId": "id", "secretAccessKey": "secret"],
            ]
            return try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: json)).destination
        }
        let valid = try decoded("bucket", "/thumbs")
        XCTAssertEqual(valid.thumbnails, .bucket)
        XCTAssertEqual(valid.thumbnailPrefix, "thumbs/")
        // Unknown values are left unset, never fail the import.
        let unknown = try decoded("cloud", "tmp/7d/thumbs/")
        XCTAssertNil(unknown.thumbnails)
        XCTAssertNil(unknown.thumbnailPrefix)
        XCTAssertEqual(unknown.thumbnailMode, .local)
        XCTAssertNil(try decoded(3, "a/../b").thumbnailPrefix)
    }

    func testAutomationFieldsAreLenient() throws {
        let json: [String: Any] = [
            "v": 1,
            "destination": [
                "id": UUID().uuidString, "name": "A", "preset": "customS3", "endpoint": "https://s3.example.com",
                "bucket": "b", "publicBaseURL": "https://files.example.com",
                "useFor": ["kinds": ["video", "nope"], "extensions": ["DMG", "a b"]],
                "shortCache": "yes",
                "cloudflareZoneId": "zone/../x",
                "hooks": [
                    ["kind": "webhook", "target": "http://example.com/hook"],
                    ["kind": "script", "target": "../evil.sh"],
                    ["kind": "carrier-pigeon", "target": "x"],
                    ["kind": "webhook", "target": "https://example.com/ok"],
                ],
            ],
            "credentials": ["accessKeyId": "id", "secretAccessKey": "secret"],
        ]
        let destination = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: json)).destination
        XCTAssertEqual(destination.useFor, FileRouting(kinds: [.video], extensions: ["dmg"]))
        XCTAssertNil(destination.shortCache)
        XCTAssertNil(destination.cloudflareZoneId)
        XCTAssertEqual(destination.hooks?.map(\.target), ["https://example.com/ok"])
    }
}
