//
//  GTHostKey.m
//  ObjectiveGitFramework
//

#import "GTHostKey.h"
#import "GTHostKey+Private.h"
#import "GTRepository+RemoteOperations.h"

#import "git2/errors.h"
#import "git2/sys/errors.h"

NSString * const GTHostKeyErrorKey = @"GTHostKeyErrorKey";

@implementation GTHostKey

- (instancetype)initWithKeyType:(NSString *)keyType rawKey:(NSData *)rawKey sha256:(NSData *)sha256 host:(NSString *)host port:(NSInteger)port {
	self = [super init];
	if (self == nil) return nil;

	_keyType = [keyType copy];
	_rawKey = [rawKey copy];
	_sha256 = [sha256 copy];
	_host = [host copy];
	_port = port;

	return self;
}

- (NSString *)description {
	return [NSString stringWithFormat:@"<%@: %p> %@ %@:%ld", self.class, self, self.keyType, self.host, (long)self.port];
}

@end

NSString *GTHostKeyTypeNameForRawType(git_cert_ssh_raw_type_t rawType) {
	switch (rawType) {
		case GIT_CERT_SSH_RAW_TYPE_RSA: return @"ssh-rsa";
		case GIT_CERT_SSH_RAW_TYPE_DSS: return @"ssh-dss";
		case GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_256: return @"ecdsa-sha2-nistp256";
		case GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_384: return @"ecdsa-sha2-nistp384";
		case GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_521: return @"ecdsa-sha2-nistp521";
		case GIT_CERT_SSH_RAW_TYPE_KEY_ED25519: return @"ssh-ed25519";
		case GIT_CERT_SSH_RAW_TYPE_UNKNOWN: break;
	}
	return @"unknown";
}

static NSInteger const GTHostKeyDefaultSSHPort = 22;

static void GTHostKeySplitHostAndPort(NSString *authority, NSString **host, NSInteger *port) {
	// Strip any user info.
	NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
	if (at.location != NSNotFound) authority = [authority substringFromIndex:NSMaxRange(at)];

	*port = GTHostKeyDefaultSSHPort;
	if ([authority hasPrefix:@"["]) {
		NSRange close = [authority rangeOfString:@"]"];
		if (close.location != NSNotFound) {
			*host = [authority substringWithRange:NSMakeRange(1, close.location - 1)];
			NSString *rest = [authority substringFromIndex:NSMaxRange(close)];
			if ([rest hasPrefix:@":"] && rest.length > 1) *port = [[rest substringFromIndex:1] integerValue];
			return;
		}
	}

	NSRange colon = [authority rangeOfString:@":" options:NSBackwardsSearch];
	if (colon.location != NSNotFound) {
		*host = [authority substringToIndex:colon.location];
		NSInteger parsedPort = [[authority substringFromIndex:NSMaxRange(colon)] integerValue];
		if (parsedPort > 0) *port = parsedPort;
	} else {
		*host = authority;
	}
}

void GTHostKeyParseHostAndPort(NSString *URLString, NSString **host, NSInteger *port) {
	*host = nil;
	*port = GTHostKeyDefaultSSHPort;
	if (URLString.length == 0) return;

	NSRange schemeRange = [URLString rangeOfString:@"://"];
	if (schemeRange.location != NSNotFound) {
		NSString *remainder = [URLString substringFromIndex:NSMaxRange(schemeRange)];
		NSRange slash = [remainder rangeOfString:@"/"];
		NSString *authority = slash.location == NSNotFound ? remainder : [remainder substringToIndex:slash.location];
		GTHostKeySplitHostAndPort(authority, host, port);
		return;
	}

	// scp-style: [user@]host:path. The port is always the default.
	NSRange colon = [URLString rangeOfString:@":"];
	NSString *authority = colon.location == NSNotFound ? URLString : [URLString substringToIndex:colon.location];
	NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
	*host = at.location == NSNotFound ? authority : [authority substringFromIndex:NSMaxRange(at)];
}

NSString *GTRemoteFetchURLString(git_remote *remote) {
	const char *url = git_remote_url(remote);
	return url != NULL ? @(url) : nil;
}

NSString *GTRemotePushURLString(git_remote *remote) {
	const char *url = git_remote_pushurl(remote) ?: git_remote_url(remote);
	return url != NULL ? @(url) : nil;
}

int GTRemoteCertificateCheckCallback(git_cert *cert, int valid, const char *host, void *payload) {
	if (cert == NULL || cert->cert_type != GIT_CERT_HOSTKEY_LIBSSH2) return GIT_PASSTHROUGH;

	GTRemoteConnectionInfo *info = payload;
	if (info == NULL || info->certificateCheckBlock == nil) {
		git_error_set_str(GIT_ERROR_SSH, "no host key check available; refusing host key");
		return GIT_ECERTIFICATE;
	}

	const git_cert_hostkey *sshCert = (const git_cert_hostkey *)cert;
	if ((sshCert->type & GIT_CERT_SSH_RAW) == 0 || (sshCert->type & GIT_CERT_SSH_SHA256) == 0) {
		git_error_set_str(GIT_ERROR_SSH, "server host key is missing its raw key or SHA-256 hash");
		return GIT_ECERTIFICATE;
	}

	NSString *urlHost = nil;
	NSInteger port = GTHostKeyDefaultSSHPort;
	GTHostKeyParseHostAndPort(info->URLString, &urlHost, &port);
	NSString *hostName = urlHost ?: (host != NULL ? @(host) : @"");

	GTHostKey *hostKey = [[GTHostKey alloc] initWithKeyType:GTHostKeyTypeNameForRawType(sshCert->raw_type)
													 rawKey:[NSData dataWithBytes:sshCert->hostkey length:sshCert->hostkey_len]
													 sha256:[NSData dataWithBytes:sshCert->hash_sha256 length:sizeof(sshCert->hash_sha256)]
													   host:hostName
													   port:port];

	if (info->certificateCheckBlock(hostKey)) return 0;

	info->rejectedHostKey = hostKey;
	git_error_set_str(GIT_ERROR_SSH, "SSH host key was rejected");
	return GIT_ECERTIFICATE;
}

git_remote_callbacks GTRemoteCallbacksForOptions(NSDictionary *options, GTRemoteConnectionInfo *info) {
	git_remote_callbacks callbacks = GIT_REMOTE_CALLBACKS_INIT;
	callbacks.credentials = (info->credProvider.credProvider != nil ? GTCredentialAcquireCallback : NULL);

	GTRemoteCertificateCheckBlock checkBlock = options[GTRepositoryRemoteOptionsCertificateCheck];
	if (checkBlock != nil) {
		info->certificateCheckBlock = checkBlock;
		callbacks.certificate_check = GTRemoteCertificateCheckCallback;
	}

	callbacks.payload = info;
	return callbacks;
}
