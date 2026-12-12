//
//  GTHostKey.h
//  ObjectiveGitFramework
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The key under which a fetch, push or pull `NSError` carries the `GTHostKey`
/// that a `GTRepositoryRemoteOptionsCertificateCheck` block rejected.
extern NSString * const GTHostKeyErrorKey;

/// An SSH server host key, as presented during the connection handshake.
@interface GTHostKey : NSObject

/// The OpenSSH name of the key type, e.g. `ssh-ed25519`, `ssh-rsa`,
/// `ecdsa-sha2-nistp256`. `unknown` if libgit2 could not identify the type.
@property (nonatomic, readonly, copy) NSString *keyType;

/// The raw public key bytes.
@property (nonatomic, readonly, copy) NSData *rawKey;

/// The 32 byte SHA-256 hash of the raw public key.
@property (nonatomic, readonly, copy) NSData *sha256;

/// The host the connection was made to.
@property (nonatomic, readonly, copy) NSString *host;

/// The port the connection was made to; 22 when the URL has none.
@property (nonatomic, readonly) NSInteger port;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
