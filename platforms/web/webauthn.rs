use crate::{abi::roc_host, roc_platform_abi::RocStr};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD as B64, Engine};
use serde::Deserialize;
use serde_json::{json, Value};
use webauthn_rs::prelude::*;

// Passkey ceremonies for `WebAuthn.roc`, with webauthn-rs. Each call is one
// JSON request and one JSON answer, or `rejected` for anything refused.

/// The largest request: 256 KiB, room for an attestation and its state.
const MAX_REQUEST: usize = 256 * 1024;

/// The relying party: the site's HTTPS origin and its display name.
#[derive(Deserialize)]
struct Party {
    origin: String,
    name: String,
}

#[derive(Deserialize)]
struct Request {
    rp: Party,
    #[serde(flatten)]
    operation: Operation,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Operation {
    /// Start registering a passkey for `user`, excluding existing credentials.
    Register {
        user: String,
        name: String,
        exclude: Vec<String>,
    },
    /// Finish a registration with the browser's attestation.
    Attest { state: String, response: String },
    /// Start a sign-in with any discoverable passkey.
    Login,
    /// Finish a sign-in with the browser's assertion and the stored credential.
    Assert {
        state: String,
        response: String,
        user: String,
        credential: String,
    },
}

/// A stable opaque 16-byte handle for an account id, the first half of its
/// SHA-256, so any id (not only a UUID) works. This deterministic hash does not
/// conceal predictable account ids from guessing.
fn handle(user: &str) -> Option<Uuid> {
    if user.is_empty() || user.len() > 256 {
        return None;
    }
    let digest = ring::digest::digest(&ring::digest::SHA256, user.as_bytes());
    Uuid::from_slice(&digest.as_ref()[..16]).ok()
}

/// The answer to a start: the browser's options, the challenge, and the
/// server state for the app to store until the ceremony finishes.
fn challenge(options: Value, state: impl serde::Serialize) -> Option<Value> {
    let options = options.get("publicKey")?;
    Some(
        json!({"options":options.to_string(),"challenge":options["challenge"].as_str()?,
        "state":serde_json::to_string(&state).ok()?}),
    )
}

/// Run one ceremony step. `None` refuses the request, whatever the reason.
fn verify(raw: &str) -> Option<Value> {
    if raw.len() > MAX_REQUEST {
        return None;
    }
    let Request { rp, operation } = serde_json::from_str(raw).ok()?;
    let origin = Url::parse(&rp.origin).ok()?;
    if origin.scheme() != "https"
        || origin.origin().ascii_serialization() != rp.origin
        || rp.name.is_empty()
    {
        return None;
    }
    let api = WebauthnBuilder::new(origin.domain()?, &origin)
        .ok()?
        .rp_name(&rp.name)
        .build()
        .ok()?;
    let key = match operation {
        Operation::Register {
            user,
            name,
            exclude,
        } => {
            if name.is_empty() || name.len() > 256 || exclude.len() > 128 {
                return None;
            }
            let ids = exclude
                .iter()
                .map(|v| B64.decode(v).map(Into::into))
                .collect::<Result<Vec<_>, _>>()
                .ok()?;
            let (options, state) = api
                .start_passkey_registration(handle(&user)?, &name, &name, Some(ids))
                .ok()?;
            let mut options = serde_json::to_value(options).ok()?;
            // Passkeys must be discoverable, so sign-in needs no user name.
            let selection = &mut options["publicKey"]["authenticatorSelection"];
            selection["residentKey"] = json!("required");
            selection["requireResidentKey"] = json!(true);
            return challenge(options, state);
        }
        Operation::Login => {
            let (options, state) = api.start_discoverable_authentication().ok()?;
            return challenge(serde_json::to_value(options).ok()?, state);
        }
        Operation::Attest { state, response } => {
            let att: RegisterPublicKeyCredential = serde_json::from_str(&response).ok()?;
            let key = api
                .finish_passkey_registration(&att, &serde_json::from_str(&state).ok()?)
                .ok()?;
            if B64.encode(key.cred_id()) != att.id
                || att.raw_id.as_slice() != key.cred_id().as_slice()
            {
                return None;
            }
            key
        }
        Operation::Assert {
            state,
            response,
            user,
            credential,
        } => {
            let mut key: Passkey = serde_json::from_str(&credential).ok()?;
            let assertion: PublicKeyCredential = serde_json::from_str(&response).ok()?;
            let (owner, id) = api.identify_discoverable_authentication(&assertion).ok()?;
            if owner != handle(&user)?
                || id != key.cred_id().as_slice()
                || B64.encode(id) != assertion.id
            {
                return None;
            }
            let result = api
                .finish_discoverable_authentication(
                    &assertion,
                    serde_json::from_str(&state).ok()?,
                    &[(&key).into()],
                )
                .ok()?;
            let prior: Credential = key.clone().into();
            // A counter that does not grow suggests a cloned authenticator,
            // and a changed backup eligibility a different one.
            if !result.user_verified()
                || (prior.counter > 0 && result.counter() <= prior.counter)
                || result.backup_eligible() != prior.backup_eligible
            {
                return None;
            }
            key.update_credential(&result)?;
            key
        }
    };
    let data: Credential = key.clone().into();
    if !data.user_verified {
        return None;
    }
    Some(
        json!({"id":B64.encode(key.cred_id()),"serialized":serde_json::to_string(&key).ok()?,
        "counter":data.counter,"eligible":data.backup_eligible,"backed_up":data.backup_state}),
    )
}

/// A panic inside webauthn-rs is a refusal too: Roc frames cannot unwind.
#[no_mangle]
pub extern "C" fn hosted_webauthn(input: RocStr) -> RocStr {
    let host = roc_host();
    let reply = crate::inline::blocking(|| std::panic::catch_unwind(|| verify(input.as_str())))
        .ok()
        .flatten();
    // SAFETY: Roc passed us one reference, and nothing reads `input` after this.
    unsafe { input.decref(host) };
    RocStr::from_str(
        &reply
            .map(|v| v.to_string())
            .unwrap_or_else(|| "rejected".into()),
        host,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ceremonies_are_unique_and_require_verification() {
        let mut req = json!({"op":"register","rp":{"origin":"https://reader.example","name":"Reader"},"user":"1","name":"test","exclude":[]});
        let first = verify(&req.to_string()).unwrap();
        let options: Value = serde_json::from_str(first["options"].as_str().unwrap()).unwrap();
        assert_eq!(options["authenticatorSelection"]["residentKey"], "required");
        assert_eq!(
            options["authenticatorSelection"]["userVerification"],
            "required"
        );
        assert_ne!(
            first["challenge"],
            verify(&req.to_string()).unwrap()["challenge"]
        );
        req["op"] = json!("login");
        let login = verify(&req.to_string()).unwrap();
        let options: Value = serde_json::from_str(login["options"].as_str().unwrap()).unwrap();
        assert_eq!(options["userVerification"], "required");
        req["rp"]["origin"] = json!("http://reader.example");
        assert!(verify(&req.to_string()).is_none());
        assert!(verify("{}").is_none());
    }
}
