uniffi::setup_scaffolding!();

#[uniffi::export]
pub fn core_version() -> String {
    muesli_core::VERSION.to_owned()
}
