module handles
  use iso_c_binding
  use geometry
  implicit none
  integer(c_int), parameter :: disk = 1, box = 2

  type, bind(c) :: handle
    type(c_ptr) :: ptr
    integer(c_int) :: tag
  end type
contains
  function new_circle(r) result(h) bind(c)
    real(c_double), value :: r
    type(handle) :: h
    type(circle), pointer :: c
    integer :: stat

    h = handle(c_null_ptr, disk)
    allocate(c, stat=stat)
    if (stat /= 0) return
    c%radius = r
    h%ptr = c_loc(c)
  end function

  function new_rectangle(w, hgt) result(h) bind(c)
    real(c_double), value :: w, hgt
    type(handle) :: h
    type(rectangle), pointer :: b
    integer :: stat

    h = handle(c_null_ptr, box)
    allocate(b, stat=stat)
    if (stat /= 0) return
    b%width = w
    b%height = hgt
    h%ptr = c_loc(b)
  end function

  integer(c_int) function measure(h, area) bind(c)
    type(handle), value :: h
    real(c_double), intent(out) :: area
    type(circle), pointer :: c
    type(rectangle), pointer :: b

    measure = 1
    if (.not. c_associated(h%ptr)) return
    select case (h%tag)
    case (disk)
      call c_f_pointer(h%ptr, c)
      call compute_area(c)
      area = c%area
    case (box)
      call c_f_pointer(h%ptr, b)
      call compute_area(b)
      area = b%area
    case default
      return
    end select
    measure = 0
  end function

  subroutine release(h) bind(c)
    type(handle), intent(inout) :: h
    type(circle), pointer :: c
    type(rectangle), pointer :: b

    if (.not. c_associated(h%ptr)) return
    select case (h%tag)
    case (disk)
      call c_f_pointer(h%ptr, c)
      deallocate(c)
    case (box)
      call c_f_pointer(h%ptr, b)
      deallocate(b)
    case default
      return
    end select
    h%ptr = c_null_ptr
  end subroutine
end module
