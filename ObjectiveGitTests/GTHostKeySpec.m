//
//  GTHostKeySpec.m
//  ObjectiveGitFramework
//

@import ObjectiveGit;
@import Nimble;
@import Quick;

#import "GTHostKey+Private.h"
#import "git2/cert.h"
#import "git2/errors.h"
#import "QuickSpec+GTFixtures.h"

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

QuickSpecEnd
