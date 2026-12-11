use coplan_document_core::{Document, Request};
use magnus::{function, method, prelude::*, Error, Ruby};

#[derive(magnus::TypedData)]
#[magnus(class = "Coplan::Native::Document", free_immediately, size)]
struct NativeDocument(Document, isize);
impl magnus::DataTypeFunctions for NativeDocument {
    fn size(&self) -> usize {
        std::mem::size_of::<Self>() + self.0.memory_bytes()
    }
}
impl NativeDocument {
    fn new(ruby: &Ruby, document: Document) -> Self {
        let bytes = document.memory_bytes().min(isize::MAX as usize) as isize;
        // Only retained buffers are accounted here, after reacquiring the GVL.
        // The parser's temporary allocations remain owned by the worker call.
        ruby.gc_adjust_memory_usage(bytes);
        Self(document, bytes)
    }
    fn dump(ruby: &Ruby, this: &Self) -> Result<String, Error> {
        this.0
            .dump()
            .map_err(|e| Error::new(ruby.exception_runtime_error(), e))
    }
    fn text(&self) -> String {
        self.0.text.clone()
    }
    fn html(&self) -> Option<String> {
        self.0.html.clone()
    }
    fn positions(&self) -> Vec<Option<i64>> {
        self.0.positions()
    }
    fn spans(&self) -> Vec<(i64, i64)> {
        self.0.spans()
    }
    fn position(&self, index: usize) -> Option<i64> {
        self.0.position(index)
    }
    fn output_at_or_after(&self, index: i64) -> Option<usize> {
        self.0.output_at_or_after(index)
    }
    fn occurrence(&self, source: i64, quote: String) -> Option<usize> {
        self.0.occurrence(source, &quote)
    }
    fn memory_bytes(&self) -> usize {
        self.0.memory_bytes()
    }
}

impl Drop for NativeDocument {
    fn drop(&mut self) {
        // SAFETY: construction and Ruby's free_immediately callback both run
        // under the GVL. No NativeDocument is sent to the parsing worker.
        unsafe { rb_sys::rb_gc_adjust_memory_usage((-self.1) as _) };
    }
}

fn compile(
    ruby: &Ruby,
    source: String,
    normalized: String,
    options: String,
) -> Result<NativeDocument, Error> {
    let request: Request = coplan_document_core::request(&options)
        .map_err(|e| Error::new(ruby.exception_arg_error(), e))?;
    without_gvl(ruby, move || {
        coplan_document_core::compile(&source, &normalized, &request)
    })
    .map(|document| NativeDocument::new(ruby, document))
}

fn splice(
    ruby: &Ruby,
    source: String,
    replacements: Vec<(usize, usize, String, String)>,
) -> Result<String, Error> {
    without_gvl(ruby, move || {
        coplan_document_core::splice(&source, &replacements)
    })
}

fn without_gvl<T, F>(ruby: &Ruby, work: F) -> Result<T, Error>
where
    F: FnOnce() -> Result<T, String> + std::panic::UnwindSafe,
{
    let mut job = Job {
        work: Some(work),
        result: None,
    };
    // Only owned Rust data crosses this boundary. Ruby interrupts are caught
    // on reacquiring the GVL so every Rust buffer is dropped normally.
    magnus::rb_sys::protect(|| {
        unsafe {
            rb_sys::rb_thread_call_without_gvl(
                Some(run::<T, F>),
                (&mut job as *mut Job<T, F>).cast(),
                None,
                std::ptr::null_mut(),
            );
        }
        0
    })?;
    match job.result {
        Some(Ok(result)) => result.map_err(|e| Error::new(ruby.exception_not_imp_error(), e)),
        _ => Err(Error::new(
            ruby.exception_runtime_error(),
            "Native document processing panicked",
        )),
    }
}

fn restore(ruby: &Ruby, json: String) -> Result<NativeDocument, Error> {
    Document::restore(&json)
        .map(|document| NativeDocument::new(ruby, document))
        .map_err(|e| Error::new(ruby.exception_arg_error(), e))
}

struct Job<T, F> {
    work: Option<F>,
    result: Option<std::thread::Result<Result<T, String>>>,
}

unsafe extern "C" fn run<T, F>(pointer: *mut std::ffi::c_void) -> *mut std::ffi::c_void
where
    F: FnOnce() -> Result<T, String> + std::panic::UnwindSafe,
{
    // SAFETY: without_gvl keeps Job alive until this callback returns.
    // No Ruby API or Ruby-owned memory is used without the GVL.
    let job = unsafe { &mut *pointer.cast::<Job<T, F>>() };
    if let Some(work) = job.work.take() {
        job.result = Some(std::panic::catch_unwind(work));
    }
    std::ptr::null_mut()
}

#[magnus::init(name = "coplan_document")]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let coplan = ruby.define_module("Coplan")?;
    let native = coplan.define_module("Native")?;
    native.define_singleton_method("compile", function!(compile, 3))?;
    native.define_singleton_method("splice", function!(splice, 2))?;
    native.define_singleton_method("restore", function!(restore, 1))?;
    let doc = native.define_class("Document", ruby.class_object())?;
    doc.define_method("dump", method!(NativeDocument::dump, 0))?;
    doc.define_method("text", method!(NativeDocument::text, 0))?;
    doc.define_method("html", method!(NativeDocument::html, 0))?;
    doc.define_method("positions", method!(NativeDocument::positions, 0))?;
    doc.define_method("spans", method!(NativeDocument::spans, 0))?;
    doc.define_method("position", method!(NativeDocument::position, 1))?;
    doc.define_method(
        "output_at_or_after",
        method!(NativeDocument::output_at_or_after, 1),
    )?;
    doc.define_method("occurrence", method!(NativeDocument::occurrence, 2))?;
    doc.define_method("memory_bytes", method!(NativeDocument::memory_bytes, 0))?;
    Ok(())
}
