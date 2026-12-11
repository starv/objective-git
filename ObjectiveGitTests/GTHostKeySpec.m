//
//  GTHostKeySpec.m
//  ObjectiveGitFramework
//

@import ObjectiveGit;
@import Nimble;
@import Quick;

#import "GTHostKey+Private.h"
#import "git2/cert.h"
#import "git2/common.h"
#import "git2/errors.h"
#import "QuickSpec+GTFixtures.h"

#import <arpa/inet.h>
#import <netinet/in.h>
#import <sys/socket.h>

/// Runs a tool to completion; returns its standard output, or nil when it fails.
static NSString *GTRunTool(NSString *path, NSArray<NSString *> *arguments) {
	NSTask *task = [[NSTask alloc] init];
	task.executableURL = [NSURL fileURLWithPath:path];
	task.arguments = arguments;
	NSPipe *output = [NSPipe pipe];
	task.standardOutput = output;
	task.standardError = [NSFileHandle fileHandleWithNullDevice];
	if (![task launchAndReturnError:NULL]) return nil;
	NSData *data = [output.fileHandleForReading readDataToEndOfFile];
	[task waitUntilExit];
	if (task.terminationStatus != 0) return nil;
	return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static struct sockaddr_in GTLoopbackAddress(in_port_t port) {
	struct sockaddr_in address;
	memset(&address, 0, sizeof(address));
	address.sin_len = sizeof(address);
	address.sin_family = AF_INET;
	address.sin_port = htons(port);
	address.sin_addr.s_addr = inet_addr("127.0.0.1");
	return address;
}

static in_port_t GTFreeLoopbackPort(void) {
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in address = GTLoopbackAddress(0);
	bind(fd, (struct sockaddr *)&address, sizeof(address));
	socklen_t length = sizeof(address);
	getsockname(fd, (struct sockaddr *)&address, &length);
	close(fd);
	return ntohs(address.sin_port);
}

static BOOL GTAcceptsLoopbackConnection(in_port_t port) {
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in address = GTLoopbackAddress(port);
	BOOL connected = connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0;
	close(fd);
	return connected;
}

static git_cert_hostkey GTSynthesizedHostKeyCert(git_cert_ssh_raw_type_t rawType, const char *rawBytes, size_t rawLength, unsigned char sha256Fill) {
	git_cert_hostkey cert;
	memset(&cert, 0, sizeof(cert));
	cert.parent.cert_type = GIT_CERT_HOSTKEY_LIBSSH2;
	cert.type = (git_cert_ssh_t)(GIT_CERT_SSH_RAW | GIT_CERT_SSH_SHA256);
	cert.raw_type = rawType;
	cert.hostkey = rawBytes;
	cert.hostkey_len = rawLength;
	memset(cert.hash_sha256, sha256Fill, sizeof(cert.hash_sha256));
	return cert;
}

QuickSpecBegin(GTHostKeySpec)

describe(@"GTRemoteCallbacksForOptions", ^{
	it(@"does not install a callback without the option", ^{
		GTRemoteConnectionInfo info = {};
		git_remote_callbacks callbacks = GTRemoteCallbacksForOptions(@{}, &info);
		expect(@(callbacks.certificate_check == NULL)).to(beTrue());

		callbacks = GTRemoteCallbacksForOptions(nil, &info);
		expect(@(callbacks.certificate_check == NULL)).to(beTrue());
	});

	it(@"installs the callback when the option is present", ^{
		GTRemoteConnectionInfo info = {};
		BOOL (^check)(GTHostKey *) = ^BOOL(GTHostKey *hostKey) { return YES; };
		git_remote_callbacks callbacks = GTRemoteCallbacksForOptions(@{ GTRepositoryRemoteOptionsCertificateCheck: check }, &info);
		expect(@(callbacks.certificate_check == NULL)).to(beFalse());
		expect(@(callbacks.certificate_check == GTRemoteCertificateCheckCallback)).to(beTrue());
		info.URLString = @"marker";
		expect(((GTRemoteConnectionInfo *)callbacks.payload)->URLString).to(equal(@"marker"));
	});
});

describe(@"connection URL for host-key evidence", ^{
	__block git_remote *remote;

	beforeEach(^{
		GTRepository *repository = self.bareFixtureRepository;
		expect(@(git_remote_create_anonymous(&remote, repository.git_repository, "ssh://git@configured.example/x.git"))).to(equal(@0));
	});

	afterEach(^{
		git_remote_free(remote);
	});

	NSString *override = @"ssh://git@other.example:2222/x.git";
	NSString *pushOverride = @"ssh://git@push.example:2200/x.git";

	it(@"uses the configured URLs without overrides", ^{
		expect(GTRemoteFetchURLString(remote, nil)).to(equal(@"ssh://git@configured.example/x.git"));
		expect(GTRemotePushURLString(remote, @{})).to(equal(@"ssh://git@configured.example/x.git"));
	});

	it(@"uses the URL override for fetch", ^{
		expect(GTRemoteFetchURLString(remote, @{ GTRepositoryRemoteOptionsURLOverride: override })).to(equal(override));
		// A push override does not affect fetch
		expect(GTRemoteFetchURLString(remote, @{ GTRepositoryRemoteOptionsPushURLOverride: pushOverride })).to(equal(@"ssh://git@configured.example/x.git"));
	});

	it(@"prefers the push override for push", ^{
		NSDictionary *options = @{ GTRepositoryRemoteOptionsURLOverride: override, GTRepositoryRemoteOptionsPushURLOverride: pushOverride };
		expect(GTRemotePushURLString(remote, options)).to(equal(pushOverride));
	});

	it(@"uses the URL override for push when no push URL is configured", ^{
		expect(GTRemotePushURLString(remote, @{ GTRepositoryRemoteOptionsURLOverride: override })).to(equal(override));
	});

	it(@"keeps the configured push URL over the URL override", ^{
		git_remote_set_instance_pushurl(remote, "ssh://git@configured-push.example/x.git");
		expect(GTRemotePushURLString(remote, @{ GTRepositoryRemoteOptionsURLOverride: override })).to(equal(@"ssh://git@configured-push.example/x.git"));
	});

	it(@"installs remote_ready only when an override is present", ^{
		GTRemoteConnectionInfo info = {};
		expect(@(GTRemoteCallbacksForOptions(@{}, &info).remote_ready == NULL)).to(beTrue());
		expect(@(GTRemoteCallbacksForOptions(@{ GTRepositoryRemoteOptionsURLOverride: override }, &info).remote_ready == NULL)).to(beFalse());
		expect(@(GTRemoteCallbacksForOptions(@{ GTRepositoryRemoteOptionsPushURLOverride: pushOverride }, &info).remote_ready == NULL)).to(beFalse());
	});

	it(@"applies the overrides to the remote instance in remote_ready", ^{
		GTRemoteConnectionInfo info = {};
		NSDictionary *options = @{ GTRepositoryRemoteOptionsURLOverride: override, GTRepositoryRemoteOptionsPushURLOverride: pushOverride };
		git_remote_callbacks callbacks = GTRemoteCallbacksForOptions(options, &info);
		expect(@(callbacks.remote_ready(remote, GIT_DIRECTION_PUSH, callbacks.payload))).to(equal(@0));
		expect(@(git_remote_url(remote))).to(equal(override));
		expect(@(git_remote_pushurl(remote))).to(equal(pushOverride));
	});
});

describe(@"certificate check callback", ^{
	it(@"passes through non-SSH certs without calling the block", ^{
		__block BOOL blockCalled = NO;
		GTRemoteConnectionInfo info = {};
		info.certificateCheckBlock = ^BOOL(GTHostKey *hostKey) {
			blockCalled = YES;
			return YES;
		};
		git_cert x509Cert = { .cert_type = GIT_CERT_X509 };

		int result = GTRemoteCertificateCheckCallback(&x509Cert, 0, "example.com", &info);

		expect(@(result)).to(equal(@(GIT_PASSTHROUGH)));
		expect(@(blockCalled)).to(beFalse());
	});

	it(@"maps an SSH host key and allows it on YES", ^{
		const char rawBytes[] = { 1, 2, 3, 4, 5 };
		git_cert_hostkey cert = GTSynthesizedHostKeyCert(GIT_CERT_SSH_RAW_TYPE_KEY_ED25519, rawBytes, sizeof(rawBytes), 0xAB);

		__block GTHostKey *received = nil;
		GTRemoteConnectionInfo info = {};
		info.URLString = @"git@github.com:owner/repo.git";
		info.certificateCheckBlock = ^BOOL(GTHostKey *hostKey) {
			received = hostKey;
			return YES;
		};

		int result = GTRemoteCertificateCheckCallback(&cert.parent, 0, "github.com", &info);

		expect(@(result)).to(equal(@0));
		expect(received.keyType).to(equal(@"ssh-ed25519"));
		expect(received.rawKey).to(equal([NSData dataWithBytes:rawBytes length:sizeof(rawBytes)]));
		expect(@(received.sha256.length)).to(equal(@32));
		unsigned char expectedHash[32];
		memset(expectedHash, 0xAB, sizeof(expectedHash));
		expect(received.sha256).to(equal([NSData dataWithBytes:expectedHash length:32]));
		expect(received.host).to(equal(@"github.com"));
		expect(@(received.port)).to(equal(@22));
	});

	it(@"prefers libgit2's host argument and takes only the port from the URL", ^{
		const char rawBytes[] = { 1 };
		git_cert_hostkey cert = GTSynthesizedHostKeyCert(GIT_CERT_SSH_RAW_TYPE_RSA, rawBytes, sizeof(rawBytes), 0);
		__block GTHostKey *received = nil;
		GTRemoteConnectionInfo info = {};
		info.URLString = @"[git@real.example:2222]:repo.git";
		info.certificateCheckBlock = ^BOOL(GTHostKey *hostKey) { received = hostKey; return YES; };

		GTRemoteCertificateCheckCallback(&cert.parent, 0, "real.example", &info);

		expect(received.host).to(equal(@"real.example"));
		expect(@(received.port)).to(equal(@2222));
	});

	it(@"fails with GIT_ECERTIFICATE on NO and records the host key", ^{
		const char rawBytes[] = { 9, 9 };
		git_cert_hostkey cert = GTSynthesizedHostKeyCert(GIT_CERT_SSH_RAW_TYPE_RSA, rawBytes, sizeof(rawBytes), 0x01);

		GTRemoteConnectionInfo info = {};
		info.URLString = @"ssh://git@example.com:2222/repo.git";
		info.certificateCheckBlock = ^BOOL(GTHostKey *hostKey) { return NO; };

		int result = GTRemoteCertificateCheckCallback(&cert.parent, 0, "example.com", &info);

		expect(@(result)).to(equal(@(GIT_ECERTIFICATE)));
		expect(info.rejectedHostKey).notTo(beNil());
		expect(info.rejectedHostKey.keyType).to(equal(@"ssh-rsa"));
		expect(info.rejectedHostKey.host).to(equal(@"example.com"));
		expect(@(info.rejectedHostKey.port)).to(equal(@2222));
	});

	it(@"fails closed when no block is set", ^{
		const char rawBytes[] = { 1 };
		git_cert_hostkey cert = GTSynthesizedHostKeyCert(GIT_CERT_SSH_RAW_TYPE_DSS, rawBytes, sizeof(rawBytes), 0);
		GTRemoteConnectionInfo info = {};

		int result = GTRemoteCertificateCheckCallback(&cert.parent, 0, "example.com", &info);

		expect(@(result)).to(equal(@(GIT_ECERTIFICATE)));
	});
});

describe(@"key type mapping", ^{
	it(@"maps every raw type to its OpenSSH name", ^{
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_RSA)).to(equal(@"ssh-rsa"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_DSS)).to(equal(@"ssh-dss"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_256)).to(equal(@"ecdsa-sha2-nistp256"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_384)).to(equal(@"ecdsa-sha2-nistp384"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_KEY_ECDSA_521)).to(equal(@"ecdsa-sha2-nistp521"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_KEY_ED25519)).to(equal(@"ssh-ed25519"));
		expect(GTHostKeyTypeNameForRawType(GIT_CERT_SSH_RAW_TYPE_UNKNOWN)).to(equal(@"unknown"));
	});
});

describe(@"URL host and port parsing", ^{
	void (^expectParse)(NSString *, NSString *, NSInteger) = ^(NSString *url, NSString *host, NSInteger port) {
		NSString *parsedHost = nil;
		NSInteger parsedPort = 0;
		GTHostKeyParseHostAndPort(url, &parsedHost, &parsedPort);
		expect(parsedHost).to(equal(host));
		expect(@(parsedPort)).to(equal(@(port)));
	};

	it(@"parses scp-style URLs", ^{
		expectParse(@"git@github.com:owner/repo.git", @"github.com", 22);
		expectParse(@"github.com:owner/repo.git", @"github.com", 22);
	});

	it(@"parses ssh:// URLs with and without ports", ^{
		expectParse(@"ssh://git@example.com:2222/owner/repo.git", @"example.com", 2222);
		expectParse(@"ssh://example.com/owner/repo.git", @"example.com", 22);
	});

	it(@"parses bracketed scp-style forms like libgit2", ^{
		expectParse(@"[git@host.example:2222]:repo.git", @"host.example", 2222);
		expectParse(@"[host.example:2222]:repo.git", @"host.example", 2222);
		expectParse(@"[git@host.example]:repo.git", @"host.example", 22);
		expectParse(@"[::1]:repo", @"::1", 22);
		expectParse(@"git@[::1]:repo", @"::1", 22);
	});

	it(@"falls back to port 22 for unparsable ports", ^{
		expectParse(@"ssh://git@example.com:abc/repo.git", @"example.com", 22);
		expectParse(@"ssh://git@example.com:22abc/repo.git", @"example.com", 22);
		expectParse(@"[git@host.example:abc]:repo.git", @"host.example", 22);
	});

	it(@"parses bracketed IPv6 hosts", ^{
		expectParse(@"ssh://git@[::1]:2200/repo.git", @"::1", 2200);
	});
});

// libgit2 (>= 1.7) asks libssh2 for the host key types `$HOME/.ssh/known_hosts` lists for the
// host; without an entry libssh2's own order applies, which puts ECDSA before ed25519. Gitonium
// relies on both behaviours, so they are pinned here against a real sshd offering three host keys.
describe(@"host key algorithm negotiation", ^{
	__block NSURL *serverDirectory;
	__block NSTask *sshd;
	__block in_port_t port;
	__block NSString *ed25519PublicKeyLine;
	__block GTRepository *repository;

	beforeEach(^{
		expect(@([NSFileManager.defaultManager isExecutableFileAtPath:@"/usr/sbin/sshd"])).to(beTrue());
		serverDirectory = [self.tempDirectoryFileURL URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
		[NSFileManager.defaultManager createDirectoryAtURL:serverDirectory withIntermediateDirectories:YES attributes:nil error:NULL];

		NSMutableString *configuration = [NSMutableString string];
		for (NSString *keyType in @[ @"ed25519", @"ecdsa", @"rsa" ]) {
			NSString *keyPath = [serverDirectory URLByAppendingPathComponent:[@"host_" stringByAppendingString:keyType]].path;
			expect(GTRunTool(@"/usr/bin/ssh-keygen", @[ @"-q", @"-t", keyType, @"-N", @"", @"-f", keyPath ])).notTo(beNil());
			[configuration appendFormat:@"HostKey %@\n", keyPath];
		}
		NSString *ed25519PublicKey = [NSString stringWithContentsOfFile:[serverDirectory URLByAppendingPathComponent:@"host_ed25519.pub"].path encoding:NSUTF8StringEncoding error:NULL];
		NSArray<NSString *> *fields = [ed25519PublicKey componentsSeparatedByString:@" "];
		ed25519PublicKeyLine = [NSString stringWithFormat:@"%@ %@", fields[0], fields[1]];

		[configuration appendFormat:@"PidFile %@\n", [serverDirectory URLByAppendingPathComponent:@"sshd.pid"].path];
		[configuration appendString:@"ListenAddress 127.0.0.1\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\nStrictModes no\n"];
		NSString *configurationPath = [serverDirectory URLByAppendingPathComponent:@"sshd_config"].path;
		[configuration writeToFile:configurationPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

		port = GTFreeLoopbackPort();
		sshd = [[NSTask alloc] init];
		sshd.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/sshd"];
		sshd.arguments = @[ @"-D", @"-e", @"-f", configurationPath, @"-p", [NSString stringWithFormat:@"%d", port] ];
		sshd.standardError = [NSFileHandle fileHandleWithNullDevice];
		expect(@([sshd launchAndReturnError:NULL])).to(beTrue());
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
		while (!GTAcceptsLoopbackConnection(port) && sshd.running && deadline.timeIntervalSinceNow > 0) {
			[NSThread sleepForTimeInterval:0.05];
		}

		repository = self.testAppFixtureRepository;
	});

	afterEach(^{
		[sshd terminate];
		[sshd waitUntilExit];
		// Back to the home directory libgit2 guesses itself.
		git_libgit2_opts(GIT_OPT_SET_HOMEDIR, NULL);
	});

	NSString * (^negotiatedKeyType)(void) = ^NSString *{
		NSString *URLString = [NSString stringWithFormat:@"ssh://%@@127.0.0.1:%d/nonexistent.git", NSUserName(), port];
		GTRemote *remote = [GTRemote createRemoteWithName:NSUUID.UUID.UUIDString URLString:URLString inRepository:repository error:NULL];
		__block NSString *keyType = nil;
		BOOL (^check)(GTHostKey *) = ^BOOL(GTHostKey *hostKey) {
			keyType = hostKey.keyType;
			return NO;
		};
		[repository fetchRemote:remote withOptions:@{ GTRepositoryRemoteOptionsCertificateCheck: check } error:NULL progress:nil];
		return keyType;
	};

	it(@"gets an ECDSA key when known_hosts has nothing for the host", ^{
		NSURL *home = [serverDirectory URLByAppendingPathComponent:@"empty-home"];
		[NSFileManager.defaultManager createDirectoryAtURL:home withIntermediateDirectories:YES attributes:nil error:NULL];
		expect(@(git_libgit2_opts(GIT_OPT_SET_HOMEDIR, home.fileSystemRepresentation))).to(equal(@0));

		expect(negotiatedKeyType()).to(equal(@"ecdsa-sha2-nistp256"));
	});

	it(@"gets the key type known_hosts lists for the host", ^{
		NSURL *home = [serverDirectory URLByAppendingPathComponent:@"home"];
		NSURL *sshDirectory = [home URLByAppendingPathComponent:@".ssh"];
		[NSFileManager.defaultManager createDirectoryAtURL:sshDirectory withIntermediateDirectories:YES attributes:nil error:NULL];
		NSString *knownHosts = [NSString stringWithFormat:@"[127.0.0.1]:%d %@\n", port, ed25519PublicKeyLine];
		[knownHosts writeToURL:[sshDirectory URLByAppendingPathComponent:@"known_hosts"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		expect(@(git_libgit2_opts(GIT_OPT_SET_HOMEDIR, home.fileSystemRepresentation))).to(equal(@0));

		expect(negotiatedKeyType()).to(equal(@"ssh-ed25519"));
	});
});

QuickSpecEnd
