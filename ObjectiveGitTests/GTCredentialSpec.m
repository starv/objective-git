//
//  GTCredentialSpec.m
//  ObjectiveGitFramework
//

@import Nimble;
@import Quick;

#import "GTCredential.h"
#import "GTCredential+Private.h"
#import "git2/credential.h"

QuickSpecBegin(GTCredentialSpec)

describe(@"GTCredentialType", ^{
	it(@"maps to the same underlying libgit2 credential type values after the git_credential rename", ^{
		expect(@(GTCredentialTypeUserPassPlaintext)).to(equal(@(GIT_CREDENTIAL_USERPASS_PLAINTEXT)));
		expect(@(GTCredentialTypeSSHKey)).to(equal(@(GIT_CREDENTIAL_SSH_KEY)));
		expect(@(GTCredentialTypeSSHCustom)).to(equal(@(GIT_CREDENTIAL_SSH_CUSTOM)));
	});
});

describe(@"+credentialWithUserName:password:error:", ^{
	it(@"creates a plaintext credential", ^{
		NSError *error = nil;
		GTCredential *credential = [GTCredential credentialWithUserName:@"user" password:@"pass" error:&error];
		expect(credential).notTo(beNil());
		expect(error).to(beNil());
	});
});

describe(@"GTCredentialAcquireCallback", ^{
	it(@"passes the full allowed-types bitmask", ^{
		__block GTCredentialTypes receivedTypes = 0;
		GTCredentialProvider *provider = [GTCredentialProvider providerWithTypesBlock:^GTCredential *(GTCredentialTypes allowedTypes, NSString *URL, NSString *userName, NSError **stopReason) {
			receivedTypes = allowedTypes;
			return [GTCredential credentialWithUserName:@"user" password:@"pass" error:NULL];
		}];
		GTCredentialAcquireCallbackInfo info = { .credProvider = provider };
		git_credential *cred = NULL;
		unsigned int allowed = GIT_CREDENTIAL_USERNAME | GIT_CREDENTIAL_SSH_KEY | GIT_CREDENTIAL_SSH_MEMORY;

		int result = GTCredentialAcquireCallback(&cred, "ssh://example.com/repo.git", "git", allowed, &info);

		expect(@(result)).to(equal(@(GIT_OK)));
		expect(@(receivedTypes)).to(equal(@(GTCredentialTypesUsername | GTCredentialTypesSSHKey | GTCredentialTypesSSHMemory)));
	});

	it(@"surfaces the provider's stop reason", ^{
		NSError *reason = [NSError errorWithDomain:@"test" code:7 userInfo:nil];
		GTCredentialProvider *provider = [GTCredentialProvider providerWithTypesBlock:^GTCredential *(GTCredentialTypes allowedTypes, NSString *URL, NSString *userName, NSError **stopReason) {
			if (stopReason != NULL) *stopReason = reason;
			return nil;
		}];
		GTCredentialAcquireCallbackInfo info = { .credProvider = provider };
		git_credential *cred = NULL;

		int result = GTCredentialAcquireCallback(&cred, "ssh://example.com/repo.git", "git", GIT_CREDENTIAL_SSH_KEY, &info);

		expect(@(result)).to(equal(@(GIT_EUSER)));
		expect(info.stopReason).to(equal(reason));
	});
});

describe(@"+credentialWithUserName:error:", ^{
	it(@"creates a username credential", ^{
		NSError *error = nil;
		GTCredential *credential = [GTCredential credentialWithUserName:@"user" error:&error];
		expect(credential).notTo(beNil());
		expect(error).to(beNil());
		expect(@(credential.git_cred->credtype)).to(equal(@(GIT_CREDENTIAL_USERNAME)));
	});
});

describe(@"+credentialWithUserName:publicKeyString:privateKeyString:passphrase:error:", ^{
	it(@"accepts an unencrypted openssh-key-v1 ed25519 key from memory", ^{
		NSString *fixturesDirectory = [[@(__FILE__) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"fixtures"];
		NSString *privateKey = [NSString stringWithContentsOfFile:[fixturesDirectory stringByAppendingPathComponent:@"ed25519_memory"] encoding:NSUTF8StringEncoding error:NULL];
		NSString *publicKey = [NSString stringWithContentsOfFile:[fixturesDirectory stringByAppendingPathComponent:@"ed25519_memory.pub"] encoding:NSUTF8StringEncoding error:NULL];
		expect(privateKey).to(beginWith(@"-----BEGIN OPENSSH PRIVATE KEY-----"));
		expect(publicKey).notTo(beNil());

		NSError *error = nil;
		GTCredential *credential = [GTCredential credentialWithUserName:@"git" publicKeyString:publicKey privateKeyString:privateKey passphrase:@"" error:&error];

		expect(credential).notTo(beNil());
		expect(error).to(beNil());
		expect(@(credential.git_cred->credtype)).to(equal(@(GIT_CREDENTIAL_SSH_MEMORY)));
	});
});

QuickSpecEnd
