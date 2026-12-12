//
//  GTCredential+Private.h
//  ObjectiveGitFramework
//
//  Created by Etienne on 10/09/13.
//  Copyright (c) 2013 GitHub, Inc. All rights reserved.
//

#import "GTCredential.h"

// If you need to authenticate an operation in libgit2, you'll have to have
// a `GTCredentialProvider` handy, like a parameter in the method you're writing,
// setup a GTCredentialAcquireCallbackInfo struct on the stack, and pass both as
// the arguments to the operation you're attempting.
//
// Example: ```
//   struct GTCredentialAcquireCallbackInfo info = { .credProvider = myProvider }
//   git_fetch_options options = GIT_FETCH_OPTIONS_INIT;
//   options.callbacks.credentials = GTCredentialAcquireCallback;
//   options.callbacks.payload = &info;
// ```
//
// `GTCredentialAcquireCallback` will act as a trampoline, and will ask the
// `GTCredentialProvider` for a `GTCredential` object corresponding to the
// information requested by `libgit2`. It is the providers's responsibility
// to check the auth type and initialize its `GTCredential` object accordingly.

typedef struct {
	__unsafe_unretained GTCredentialProvider *credProvider;
	// Set by `GTCredentialAcquireCallback` when the provider declines and gives a reason.
	__strong NSError *stopReason;
} GTCredentialAcquireCallbackInfo;

int GTCredentialAcquireCallback(git_credential **cred, const char *url, const char *username_from_url, unsigned int allowed_types, void *payload);
