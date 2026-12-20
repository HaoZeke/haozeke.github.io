module geometry
  use iso_c_binding, only: c_double
  implicit none

  type :: shape
    real(c_double) :: area = 0
  end type

  type, extends(shape) :: circle
    real(c_double) :: radius
  end type

  type, extends(shape) :: rectangle
    real(c_double) :: width, height
  end type
contains
  subroutine compute_area(s)
    class(shape), intent(inout) :: s

    select type (s)
    type is (circle)
      s%area = acos(-1.0_c_double) * s%radius**2
    type is (rectangle)
      s%area = s%width * s%height
    end select
  end subroutine
end module
