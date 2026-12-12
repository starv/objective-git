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

/// Parses a port like libgit2's default handling: strictly numeric and in
/// range, otherwise the default SSH port.
static NSInteger GTHostKeyPortFromString(NSString *portString) {
	if (portString.length == 0 || portString.length > 5) return GTHostKeyDefaultSSHPort;
	NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
	if ([portString rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return GTHostKeyDefaultSSHPort;
	NSInteger port = portString.integerValue;
	return (port > 0 && port <= 65535) ? port : GTHostKeyDefaultSSHPort;
}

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
			if ([rest hasPrefix:@":"]) *port = GTHostKeyPortFromString([rest substringFromIndex:1]);
			return;
		}
	}

	NSRange colon = [authority rangeOfString:@":" options:NSBackwardsSearch];
	if (colon.location != NSNotFound) {
		*host = [authority substringToIndex:colon.location];
		*port = GTHostKeyPortFromString([authority substringFromIndex:NSMaxRange(colon)]);
	} else {
		*host = authority;
	}
}

/// Handles the scp forms libgit2 accepts: `[user@]host:path`,
/// `[user@][ipv6]:path` and the bracketed `[user@host:port]:path`.
static void GTHostKeyParseSCPHostAndPort(NSString *URLString, NSString **host, NSInteger *port) {
	*port = GTHostKeyDefaultSSHPort;

	if ([URLString hasPrefix:@"["]) {
		NSString *inside = [URLString substringFromIndex:1];
		NSRange at = [inside rangeOfString:@"@"];
		NSRange firstColon = [inside rangeOfString:@":"];
		NSString *hostPart = (at.location != NSNotFound && (firstColon.location == NSNotFound || at.location < firstColon.location)) ? [inside substringFromIndex:NSMaxRange(at)] : inside;

		if ([hostPart hasPrefix:@"["]) {
			// [user@[ipv6]:port]:path
			NSRange close = [hostPart rangeOfString:@"]"];
			if (close.location != NSNotFound) {
				*host = [hostPart substringWithRange:NSMakeRange(1, close.location - 1)];
				NSString *rest = [hostPart substringFromIndex:NSMaxRange(close)];
				if ([rest hasPrefix:@":"]) {
					NSRange end = [rest rangeOfString:@"]"];
					if (end.location != NSNotFound) *port = GTHostKeyPortFromString([rest substringWithRange:NSMakeRange(1, end.location - 1)]);
				}
				return;
			}
		}

		NSRange bracketEnd = [hostPart rangeOfString:@"]"];
		if (bracketEnd.location != NSNotFound) {
			NSString *hostAndPort = [hostPart substringToIndex:bracketEnd.location];
			NSRange colon = [hostAndPort rangeOfString:@":"];
			if (colon.location != NSNotFound) {
				// Not a bare IPv6 literal: [host:port]:path
				if ([hostAndPort rangeOfString:@":" options:0 range:NSMakeRange(NSMaxRange(colon), hostAndPort.length - NSMaxRange(colon))].location == NSNotFound) {
					*host = [hostAndPort substringToIndex:colon.location];
					*port = GTHostKeyPortFromString([hostAndPort substringFromIndex:NSMaxRange(colon)]);
					return;
				}
				// [::1]:path, an IPv6 literal.
				*host = hostAndPort;
				return;
			}
			*host = hostAndPort;
			return;
		}
	}

	NSString *remainder = URLString;
	NSRange userEnd = [remainder rangeOfString:@"@"];
	NSRange firstColon = [remainder rangeOfString:@":"];
	if (userEnd.location != NSNotFound && (firstColon.location == NSNotFound || userEnd.location < firstColon.location)) {
		remainder = [remainder substringFromIndex:NSMaxRange(userEnd)];
	}
	if ([remainder hasPrefix:@"["]) {
		NSRange close = [remainder rangeOfString:@"]"];
		if (close.location != NSNotFound) {
			*host = [remainder substringWithRange:NSMakeRange(1, close.location - 1)];
			return;
		}
	}
	NSRange colon = [remainder rangeOfString:@":"];
	*host = colon.location == NSNotFound ? remainder : [remainder substringToIndex:colon.location];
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

	GTHostKeyParseSCPHostAndPort(URLString, host, port);
}

static NSString *GTRemoteStringOption(NSDictionary *options, NSString *key) {
	id value = options[key];
	return ([value isKindOfClass:NSString.class] && [value length] > 0) ? value : nil;
}

NSString *GTRemoteFetchURLString(git_remote *remote, NSDictionary *options) {
	NSString *override = GTRemoteStringOption(options, GTRepositoryRemoteOptionsURLOverride);
	if (override != nil) return override;

	const char *url = git_remote_url(remote);
	return url != NULL ? @(url) : nil;
}

NSString *GTRemotePushURLString(git_remote *remote, NSDictionary *options) {
	// Mirrors libgit2: a push connects to the instance push URL if set, else
	// the instance URL. `remote_ready` sets the instance push URL from the push
	// override and the instance URL from the URL override, so a URL override
	// only wins over the configured push URL when none is configured.
	NSString *pushOverride = GTRemoteStringOption(options, GTRepositoryRemoteOptionsPushURLOverride);
	if (pushOverride != nil) return pushOverride;

	const char *configuredPushURL = git_remote_pushurl(remote);
	if (configuredPushURL != NULL) return @(configuredPushURL);

	NSString *override = GTRemoteStringOption(options, GTRepositoryRemoteOptionsURLOverride);
	if (override != nil) return override;

	const char *url = git_remote_url(remote);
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
	// libgit2's host argument is authoritative for the host contacted; only
	// the port is taken from the URL.
	NSString *hostName = host != NULL ? @(host) : (urlHost ?: @"");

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

static int GTRemoteReadyCallback(git_remote *remote, int direction, void *payload) {
	GTRemoteConnectionInfo *info = payload;
	if (info == NULL) return 0;

	if (info->URLOverride != nil) {
		int gitError = git_remote_set_instance_url(remote, info->URLOverride.UTF8String);
		if (gitError != GIT_OK) return gitError;
	}

	if (direction == GIT_DIRECTION_PUSH && info->pushURLOverride != nil) {
		int gitError = git_remote_set_instance_pushurl(remote, info->pushURLOverride.UTF8String);
		if (gitError != GIT_OK) return gitError;
	}

	return 0;
}

git_remote_callbacks GTRemoteCallbacksForOptions(NSDictionary *options, GTRemoteConnectionInfo *info) {
	git_remote_callbacks callbacks = GIT_REMOTE_CALLBACKS_INIT;
	callbacks.credentials = (info->credProvider.credProvider != nil ? GTCredentialAcquireCallback : NULL);

	GTRemoteCertificateCheckBlock checkBlock = options[GTRepositoryRemoteOptionsCertificateCheck];
	if (checkBlock != nil) {
		info->certificateCheckBlock = checkBlock;
		callbacks.certificate_check = GTRemoteCertificateCheckCallback;
	}

	info->URLOverride = GTRemoteStringOption(options, GTRepositoryRemoteOptionsURLOverride);
	info->pushURLOverride = GTRemoteStringOption(options, GTRepositoryRemoteOptionsPushURLOverride);
	if (info->URLOverride != nil || info->pushURLOverride != nil) {
		callbacks.remote_ready = GTRemoteReadyCallback;
	}

	callbacks.payload = info;
	return callbacks;
}
