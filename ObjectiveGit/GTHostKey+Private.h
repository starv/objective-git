//
//  GTHostKey+Private.h
//  ObjectiveGitFramework
//

#import "GTHostKey.h"
#import "GTCredential+Private.h"

#import "git2/cert.h"
#import "git2/remote.h"

NS_ASSUME_NONNULL_BEGIN

/// A `BOOL (^)(GTHostKey *)` block: YES allows the host key, NO rejects it.
typedef BOOL (^GTRemoteCertificateCheckBlock)(GTHostKey *hostKey);
typedef void (^GTRemoteFetchTransferProgressBlock)(const git_indexer_progress *stats, BOOL *stop);
typedef void (^GTRemotePushTransferProgressBlock)(unsigned int current, unsigned int total, size_t bytes, BOOL *stop);

/// The payload handed to libgit2 for fetch and push connections.
typedef struct {
	GTCredentialAcquireCallbackInfo credProvider;
	__unsafe_unretained GTRemoteFetchTransferProgressBlock _Nullable fetchProgressBlock;
	__unsafe_unretained GTRemotePushTransferProgressBlock _Nullable pushProgressBlock;
	git_direction direction;
	/// The user's host-key check; nil unless the option was supplied.
	__strong GTRemoteCertificateCheckBlock _Nullable certificateCheckBlock;
	/// The URL the operation connects to, used to derive host and port.
	__strong NSString * _Nullable URLString;
	/// Set by the certificate check when the block rejects a host key.
	__strong GTHostKey * _Nullable rejectedHostKey;
} GTRemoteConnectionInfo;

/// Builds the remote callbacks shared by fetch and push for the given options.
/// `credentials` and `certificate_check` are only installed when the matching
/// option is present; `payload` points at `info`.
git_remote_callbacks GTRemoteCallbacksForOptions(NSDictionary * _Nullable options, GTRemoteConnectionInfo *info);

/// The libgit2 `certificate_check` trampoline. Returns `GIT_PASSTHROUGH` for
/// anything that is not an SSH host key, 0 when the block allows the key and
/// `GIT_ECERTIFICATE` when it rejects it (or no block is set).
int GTRemoteCertificateCheckCallback(git_cert *cert, int valid, const char *host, void *payload);

/// The URL a fetch (or pull) connects to.
NSString * _Nullable GTRemoteFetchURLString(git_remote *remote);

/// The URL a push connects to: the push URL, falling back to the URL.
NSString * _Nullable GTRemotePushURLString(git_remote *remote);

/// The OpenSSH name for a raw host key type, or `unknown`.
NSString *GTHostKeyTypeNameForRawType(git_cert_ssh_raw_type_t rawType);

/// Extracts host and port from an scp-style (`user@host:path`) or `ssh://`
/// URL. The port is 22 when the URL has none.
void GTHostKeyParseHostAndPort(NSString * _Nullable URLString, NSString * _Nullable * _Nonnull host, NSInteger *port);

@interface GTHostKey ()
- (instancetype)initWithKeyType:(NSString *)keyType rawKey:(NSData *)rawKey sha256:(NSData *)sha256 host:(NSString *)host port:(NSInteger)port NS_DESIGNATED_INITIALIZER;
@end

NS_ASSUME_NONNULL_END
